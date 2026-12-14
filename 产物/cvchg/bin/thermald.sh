#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"
# ============================================================================
# thermald.sh — 超低功耗集成动态温控、游戏解放与 Horae 协同守护进程
#   功耗与开销优化：
#     1) 全链路 sysfs/procfs 采用 Shell 内置 read -r，消除 cat/tr 子进程 fork
#     2) 息屏空闲态自动进入 15s 深度休眠（跳过游戏/相机/SoC温区轮询）
#     3) 支持 SIGUSR1 瞬时唤醒（service.sh 检测到插电后毫秒级拉起，无延迟）
#     4) Horae 校验与空闲状态落盘按周期节流，大幅降低后台 CPU 唤醒与 I/O
#   零冲突保证：绝不触碰 /proc/oplus-votable/* 与 thermal_zone*/emul_temp
# ============================================================================
case "$0" in
    */*) _tdir=${0%/*} ;;
    *)   _tdir=. ;;
esac
MODDIR=$(cd "$_tdir/.." 2>/dev/null && pwd)
[ -n "$MODDIR" ] || MODDIR=/data/adb/modules/cvchg

[ -r "$MODDIR/lib/thermal_common.sh" ] || exit 1
. "$MODDIR/lib/thermal_common.sh"

LOGDIR="$MODDIR/logs"
mkdir -p "$LOGDIR" 2>/dev/null
LOG_FILE="$LOGDIR/thermald.log"
CONF="$MODDIR/thermal.conf"
CONF_BAK="$MODDIR/thermal.conf.bak"
GAME_CONFIG="$MODDIR/games.conf"
CAMERA_LIST="$MODDIR/camera_list.conf"
STOPPED_FILE="$LOGDIR/.thermald_stopped_svcs"
LOCKD="$LOGDIR/.thermald.lock"
STATE_FILE="$LOGDIR/.thermald_state"
USAGE_FILE="$LOGDIR/.usage_stats"
TRACE_FILE="$LOGDIR/diag_trace.log"
BATT_CAP="/sys/class/power_supply/battery/capacity"

BATT_STATUS="/sys/class/power_supply/battery/status"
BATT_TEMP="/sys/class/power_supply/battery/temp"
TEMP_NODE="/proc/shell-temp"
CPUFREQ_NODE="/proc/game_opt/disable_cpufreq_limit"
USB_ONLINE="/sys/class/power_supply/usb/online"
AC_ONLINE="/sys/class/power_supply/ac/online"
WLS_ONLINE="/sys/class/power_supply/wireless/online"

FAKE_TEMP=40000
DUMPSYS_TTL=6

th_log() {
    printf '[%s] %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null
}

# 0-fork 单行 sysfs/procfs 读取，结果存入 $_r（兼容 mksh/dash/busybox）
_CR=$(printf '\r')
read_line() {
    _r=""
    [ -r "$1" ] || return 1
    IFS= read -r _r < "$1" 2>/dev/null || [ -n "$_r" ] || return 1
    _r=${_r%"$_CR"}
    return 0
}

# ---- 单实例锁 ----
th_lock_acquire() {
    local try=0 opid=""
    while [ "$try" -lt 3 ]; do
        if mkdir "$LOCKD" 2>/dev/null; then
            printf '%s\n' "$$" > "$LOCKD/pid" 2>/dev/null
            return 0
        fi
        read_line "$LOCKD/pid" && opid=$_r || opid=""
        case "$opid" in
            ''|*[!0-9]*) ;;
            *)
                if [ "$opid" -gt 1 ] && kill -0 "$opid" 2>/dev/null; then
                    if [ ! -r "/proc/$opid/cmdline" ] || tr '\0' ' ' < "/proc/$opid/cmdline" 2>/dev/null | grep -q 'thermald\.sh'; then
                        return 1
                    fi
                fi
                ;;
        esac
        rm -rf "$LOCKD" 2>/dev/null
        try=$((try + 1))
    done
    return 1
}

th_lock_release() {
    local opid=""
    read_line "$LOCKD/pid" && opid=$_r || opid=""
    [ "$opid" = "$$" ] && rm -rf "$LOCKD" 2>/dev/null
}

if ! th_lock_acquire; then
    exit 0
fi

# 支持 SIGUSR1 立即打断休眠（插电瞬间毫秒级唤醒）
_nap_pid=""
_wake_now=0
on_usr1() {
    _wake_now=1
    [ -n "$_nap_pid" ] && kill "$_nap_pid" 2>/dev/null
}
trap on_usr1 USR1

nap() {
    _wake_now=0
    sleep "$1" &
    _nap_pid=$!
    wait "$_nap_pid" 2>/dev/null
    _nap_pid=""
}

# 探测背光亮度节点，用于 0-fork 快速判定息屏（无节点时安全回退）
BL_NODE=""
detect_backlight() {
    local f
    for f in /sys/class/backlight/panel0-backlight/brightness \
             /sys/class/backlight/*/brightness \
             /sys/class/leds/lcd-backlight/brightness; do
        if [ -r "$f" ]; then
            BL_NODE="$f"
            return 0
        fi
    done
    return 1
}

# 快速判断息屏：仅在明确读到亮度为 0 时返回 0（息屏），其余情况返回 1（亮屏或未知）
is_screen_off_fast() {
    [ -n "$BL_NODE" ] || return 1
    read_line "$BL_NODE" || return 1
    [ "$_r" = "0" ]
}

ensure_th_conf() {
    if ! th_conf_is_valid "$CONF"; then
        if th_conf_is_valid "$CONF_BAK"; then
            th_conf_read "$CONF_BAK"
            th_conf_write_atomic "$CONF"
            th_log "thermal.conf 缺失或损坏，已从备份恢复"
        else
            th_conf_defaults
            th_conf_write_atomic "$CONF"
            th_log "已生成默认 thermal.conf"
        fi
    fi
    [ -f "$GAME_CONFIG" ] || {
        printf '# 游戏名单（每行一个包名，保存后自动热加载）\ncom.tencent.tmgp.speedmobile\ncom.tencent.tmgp.sgame\n' > "$GAME_CONFIG"
        chmod 0644 "$GAME_CONFIG" 2>/dev/null
    }
}

read_games() {
    GAMES=$(tr -d '\r' 2>/dev/null < "$GAME_CONFIG" | sed -e 's/#.*//' -e 's/[[:space:]]//g' | grep -v '^$')
    GAMES_N=0
    local _g
    for _g in $GAMES; do GAMES_N=$((GAMES_N + 1)); done
}

read_camera() {
    CAMERA_PKGS=$(tr -d '\r' 2>/dev/null < "$CAMERA_LIST" | sed -e 's/#.*//' -e 's/[[:space:]]//g' | grep -v '^$')
}

rotate_th_log() {
    local n
    [ -f "$LOG_FILE" ] || return 0
    n=$(wc -l < "$LOG_FILE" 2>/dev/null)
    n=${n##* }
    if [ "${n:-0}" -gt "${TH_LOG_MAX_LINES:-150}" ]; then
        tail -n "${TH_LOG_MAX_LINES:-150}" "$LOG_FILE" > "$LOG_FILE.tmp.$$" 2>/dev/null && mv -f "$LOG_FILE.tmp.$$" "$LOG_FILE" 2>/dev/null
    fi
}

# 0-fork 电池温度读取（单位 0.1℃）
read_batt_tenth() {
    local t=""
    if read_line "$BATT_TEMP"; then
        t=$_r
    elif read_line /sys/class/power_supply/bms/temp; then
        t=$_r
    fi
    case "$t" in ''|*[!0-9]*) SNAP_BATT=""; return 1 ;; esac
    [ "$t" -gt 1000 ] && t=$((t / 100))
    SNAP_BATT=$t
    return 0
}

SOC_DROP=""
HOT_PREV_F=""
HOT_PREV_V=""
HOT_STUCK=0

find_soc_zones() {
    local z ty _em
    SOC_TEMP_FILES=""
    SOC_SKIPPED=0
    SOC_ZONE_N=0
    if [ "$TH_SOC_FILTER" != "1" ]; then
        SOC_DROP=""
        HOT_STUCK=0
    fi
    for z in /sys/class/thermal/thermal_zone*; do
        [ -d "$z" ] || continue
        read_line "$z/type" || continue
        ty=$_r
        [ -n "$ty" ] || continue
        case ",$TH_SOC_IGNORE," in *",$ty,"*) continue ;; esac
        if ! th_zone_is_temp "$ty"; then
            case "$ty" in cpu*|gpu*) SOC_SKIPPED=$((SOC_SKIPPED + 1)) ;; esac
            continue
        fi
        if [ "$TH_SOC_FILTER" = "1" ] && read_line "$z/emul_temp"; then
            _em=$_r
            case "$_em" in
                ''|*[!0-9]*|0) ;;
                *)
                    case " $SOC_DROP " in *" $z "*) ;; *) SOC_DROP="$SOC_DROP $z" ;; esac
                    continue
                    ;;
            esac
        fi
        SOC_TEMP_FILES="$SOC_TEMP_FILES $z/temp"
        SOC_ZONE_N=$((SOC_ZONE_N + 1))
    done
}

# 0-fork 温度快照（仅在工作态或定期刷新时扫描 SoC 温区）
snap_temps() {
    local scan_soc=${1:-1} _retry=0 f z t _need_hits _min_mc
    read_batt_tenth || true
    if [ "$scan_soc" != "1" ]; then
        return 0
    fi
    _min_mc=$((TH_SOC_MIN_VALID * 1000))
    while [ "$_retry" -lt 3 ]; do
        SNAP_SOC=0; SNAP_SOC2=0; SNAP_HOT=""; SNAP_HOTF=""
        for f in $SOC_TEMP_FILES; do
            z="${f%/temp}"
            if [ "$TH_SOC_FILTER" = "1" ]; then
                case " $SOC_DROP " in *" $z "*) continue ;; esac
            fi
            read_line "$f" || continue
            t=$_r
            case "$t" in ''|*[!0-9]*) continue ;; esac
            [ "$t" -lt "$_min_mc" ] && continue
            [ "$t" -gt 150000 ] && continue
            if [ "$t" -gt "$SNAP_SOC" ]; then
                SNAP_SOC2=$SNAP_SOC
                SNAP_SOC=$t
                SNAP_HOTF="$z"
            elif [ "$t" -gt "$SNAP_SOC2" ]; then
                SNAP_SOC2=$t
            fi
        done

        if [ "$TH_SOC_FILTER" = "1" ] && [ -n "$SNAP_HOTF" ]; then
            if [ "$SNAP_HOTF" = "$HOT_PREV_F" ] && [ "$SNAP_SOC" = "$HOT_PREV_V" ]; then
                HOT_STUCK=$((HOT_STUCK + 1))
                _need_hits=15
                if [ "$SNAP_SOC" -ge 85000 ] && [ $((SNAP_SOC % 1000)) -eq 0 ] && [ "${SNAP_BATT:-0}" -lt 430 ]; then
                    _need_hits=2
                fi
                if [ "$HOT_STUCK" -ge "$_need_hits" ] && [ "$SNAP_SOC" -ge 80000 ]; then
                    case " $SOC_DROP " in *" $SNAP_HOTF "*) ;; *) SOC_DROP="$SOC_DROP $SNAP_HOTF" ;; esac
                    read_line "$SNAP_HOTF/type" || _r="unknown"
                    th_log "温区 $_r 连续 ${HOT_STUCK} 次恒为 $((SNAP_SOC / 1000))℃(阈值/卡死节点), 已剔除"
                    HOT_STUCK=0; HOT_PREV_F=""; HOT_PREV_V=""
                    _retry=$((_retry + 1))
                    continue
                fi
            else
                HOT_STUCK=0
            fi
            HOT_PREV_F="$SNAP_HOTF"
            HOT_PREV_V="$SNAP_SOC"
        fi
        break
    done
    if [ -n "$SNAP_HOTF" ] && read_line "$SNAP_HOTF/type"; then
        SNAP_HOT=$_r
    fi
}

_SOC_DROP_NAMES=""
_SOC_DROP_COUNT=0
soc_drop_names() {
    local _z
    _SOC_DROP_NAMES=""
    _SOC_DROP_COUNT=0
    [ "$TH_SOC_FILTER" = "1" ] || return 0
    for _z in $SOC_DROP; do
        if read_line "$_z/type" && [ -n "$_r" ]; then
            _SOC_DROP_NAMES="${_SOC_DROP_NAMES:+$_SOC_DROP_NAMES }$_r"
            _SOC_DROP_COUNT=$((_SOC_DROP_COUNT + 1))
        fi
    done
}

fmt_tenth() { echo "$(($1 / 10)).$(($1 % 10))"; }

FG_CACHE=""; FG_TS=0; SCREEN_CACHE=""; SCR_TS=0

fg_pkg_dumpsys() {
    local now=$1
    if [ $((now - FG_TS)) -ge "$DUMPSYS_TTL" ]; then
        FG_CACHE=$(dumpsys activity activities 2>/dev/null | grep -E 'topResumedActivity|mResumedActivity|ResumedActivity' \
            | sed -n 's/.* u[0-9]* \([A-Za-z0-9_.]*\)\/.*/\1/p' | sort -u)
        FG_TS=$now
    fi
    [ -n "$FG_CACHE" ] && echo "$FG_CACHE"
}

screen_awake() {
    local now=$1 w
    if [ -n "$BL_NODE" ] && read_line "$BL_NODE"; then
        [ "$_r" != "0" ]
        return $?
    fi
    if [ $((now - SCR_TS)) -ge 4 ]; then
        w=$(dumpsys power 2>/dev/null | grep -m1 -o 'mWakefulness=[A-Za-z]*')
        SCREEN_CACHE="$w"
        SCR_TS=$now
    fi
    [ -z "$SCREEN_CACHE" ] || [ "$SCREEN_CACHE" = "mWakefulness=Awake" ]
}

DET_GAME_PID=""
detect_game() {
    local now=$1 pkg pids pid fg cs skip_dump _any
    [ -n "$GAMES" ] || return 1
    if [ -n "$CUR_GAME" ] && [ -n "$DET_GAME_PID" ]; then
        if read_line "/proc/$DET_GAME_PID/cpuset"; then
            case "$_r" in
                */top-app*)
                    if screen_awake "$now"; then
                        DET_GAME="$CUR_GAME"
                        return 0
                    fi
                    ;;
            esac
        fi
        DET_GAME_PID=""
    fi
    _any=$(pidof $GAMES 2>/dev/null)
    if [ -z "$_any" ]; then
        DET_GAME=""
        DET_GAME_PID=""
        return 1
    fi
    for pkg in $GAMES; do
        pids=$(pidof "$pkg" 2>/dev/null)
        [ -n "$pids" ] || continue
        fg=0; cs=""; skip_dump=0; DET_GAME_PID=""
        for pid in $pids; do
            read_line "/proc/$pid/cpuset" && cs=$_r || cs=""
            case "$cs" in
                */top-app*) fg=1; DET_GAME_PID=$pid; break ;;
                */background*|*/restricted*) skip_dump=1 ;;
            esac
        done
        if [ "$fg" = 0 ] && [ "$skip_dump" = 0 ]; then
            fg_pkg_dumpsys "$now" | grep -qxF "$pkg" && fg=1
        fi
        if [ "$fg" = 1 ] && screen_awake "$now"; then
            DET_GAME="$pkg"
            return 0
        fi
    done
    DET_GAME=""
    DET_GAME_PID=""
    return 1
}

camera_active() {
    local now=$1 _c _cpids _cp _cfg _cskip _ccs
    [ -n "$CAMERA_PKGS" ] || return 1
    for _c in $CAMERA_PKGS; do
        _cpids=$(pidof "$_c" 2>/dev/null)
        [ -n "$_cpids" ] || continue
        _cfg=0; _cskip=0
        for _cp in $_cpids; do
            read_line "/proc/$_cp/cpuset" && _ccs=$_r || _ccs=""
            case "$_ccs" in
                */top-app*) _cfg=1; break ;;
                */background*|*/restricted*) _cskip=1 ;;
            esac
        done
        if [ "$_cfg" = 0 ] && [ "$_cskip" = 0 ]; then
            fg_pkg_dumpsys "$now" | grep -qxF "$_c" && _cfg=1
        fi
        if [ "$_cfg" = 1 ] && screen_awake "$now"; then
            return 0
        fi
    done
    return 1
}

# 0-fork 满电待机判定：status=Full，或 SOC>=98 且 cvchg 已进入 done_full 交还涓流
is_charge_full_idle() {
    [ "$1" = "Full" ] && return 0
    [ "${CUR_SOC:-0}" -ge 98 ] || return 1
    [ -r "$LOGDIR/.state" ] || return 1
    local _sk _sv
    while IFS='=' read -r _sk _sv || [ -n "$_sk" ]; do
        if [ "$_sk" = "PHASE" ]; then
            [ "$_sv" = "done_full" ] && return 0
            return 1
        fi
    done < "$LOGDIR/.state"
    return 1
}

# 0-fork 插电检测
is_plugged() {
    local _onf
    case "$1" in
        Charging|Full|"Not charging") return 0 ;;
    esac
    for _onf in "$USB_ONLINE" "$AC_ONLINE" "$WLS_ONLINE" /sys/class/oplus_chg/usb/online /sys/class/oplus_chg/wireless/online; do
        if read_line "$_onf" && [ "$_r" = "1" ]; then
            return 0
        fi
    done
    return 1
}

set_shell_temp() {
    local i
    [ -e "$TEMP_NODE" ] || return 9
    for i in 0 1 2 3 4 5 6 7; do
        echo "$i $1" > "$TEMP_NODE" 2>/dev/null
    done
    return 0
}

set_cpufreq() {
    [ -e "$CPUFREQ_NODE" ] || return 9
    echo "$1" > "$CPUFREQ_NODE" 2>/dev/null
}

stop_thermal_svcs() {
    local s
    for s in $TH_THERMAL_SVCS; do
        [ "$(getprop "init.svc.$s" 2>/dev/null)" = "running" ] || continue
        setprop ctl.stop "$s" 2>/dev/null
        grep -qx "$s" "$STOPPED_FILE" 2>/dev/null || echo "$s" >> "$STOPPED_FILE"
        th_log "已停止温控服务: $s"
    done
}

start_thermal_svcs() {
    local s _st _done=""
    if [ -s "$STOPPED_FILE" ]; then
        while IFS= read -r s || [ -n "$s" ]; do
            [ -n "$s" ] || continue
            _st=$(getprop "init.svc.$s" 2>/dev/null)
            if [ -n "$_st" ] && [ "$_st" != "running" ]; then
                setprop ctl.start "$s" 2>/dev/null && th_log "已恢复温控服务: $s"
            fi
            _done="$_done $s "
        done < "$STOPPED_FILE"
        : > "$STOPPED_FILE"
    fi
    # 兜底：若模块重启/升级后 .thermald_stopped_svcs 为空，仍确保被停用的受管温控服务回到 running
    for s in $TH_THERMAL_SVCS; do
        case "$_done" in *" $s "*) continue ;; esac
        if [ "$(getprop "init.svc.$s" 2>/dev/null)" = "stopped" ]; then
            setprop ctl.start "$s" 2>/dev/null && th_log "已恢复温控服务: $s"
        fi
    done
}

enforce_horae_off() {
    local _hst
    if [ "$(getprop "$TH_HORAE_PROP" 2>/dev/null)" != "0" ]; then
        resetprop "$TH_HORAE_PROP" 0 2>/dev/null || true
        setprop "$TH_HORAE_PROP" 0 2>/dev/null || true
    fi
    _hst=$(getprop "init.svc.$TH_HORAE_SVC" 2>/dev/null)
    [ -n "$_hst" ] && [ "$_hst" != "stopped" ] && setprop ctl.stop "$TH_HORAE_SVC" 2>/dev/null
}

lvl_name() {
    case "$1" in
        0) echo "系统默认温控" ;;
        1) echo "充电协同快充" ;;
        2) echo "游戏高性能" ;;
        3) echo "游戏过温降档" ;;
        *) echo "初始化" ;;
    esac
}

LEVEL=-1
HORAE_APPLIED=""

apply_level() {
    local new=$1 note=$2
    [ "$new" = "$LEVEL" ] && return 0
    case "$new" in
        0) set_shell_temp 0;          start_thermal_svcs; set_cpufreq 0 ;;
        1) set_shell_temp $FAKE_TEMP; stop_thermal_svcs;  set_cpufreq 0 ;;
        2) set_shell_temp $FAKE_TEMP; stop_thermal_svcs;  set_cpufreq 1 ;;
        3) set_shell_temp $FAKE_TEMP; stop_thermal_svcs;  set_cpufreq 0 ;;
    esac
    [ "$LEVEL" = "-1" ] && [ "$new" = "0" ] || th_log "$(lvl_name "$LEVEL") -> $(lvl_name "$new") $note"
    LEVEL=$new
    STATE_DIRTY=1
}

file_sig() {
    stat -c '%Y.%s' "$CONF" "$GAME_CONFIG" "$CAMERA_LIST" 2>/dev/null
}

# ---- 0-fork 双口径离电使用时间与亮屏时间(SOT)统计 ----
U_UNPLUG_TS=0; U_UNPLUG_SOT=0; U_UNPLUG_SOC=0
U_FULL_TS=0; U_FULL_SOT=0; U_FULL_CHG_SEC=0; U_FULL_SOC=0
U_SEEN_FULL=0; U_PREV_PLUG=-1; U_PREV_SCR=0; U_PREV_TS=0; U_LAST_SAVE_TS=0

read_soc_fast() {
    if read_line "$BATT_CAP"; then
        case "$_r" in ''|*[!0-9]*) return 1 ;; esac
        CUR_SOC=$_r
        return 0
    fi
    return 1
}

usage_load() {
    local k v
    [ -r "$USAGE_FILE" ] || return 0
    while IFS='=' read -r k v || [ -n "$k" ]; do
        case "$v" in ''|*[!0-9]*) continue ;; esac
        case "$k" in
            U_UNPLUG_TS)    U_UNPLUG_TS=$v ;;
            U_UNPLUG_SOT)   U_UNPLUG_SOT=$v ;;
            U_UNPLUG_SOC)   U_UNPLUG_SOC=$v ;;
            U_FULL_TS)      U_FULL_TS=$v ;;
            U_FULL_SOT)     U_FULL_SOT=$v ;;
            U_FULL_CHG_SEC) U_FULL_CHG_SEC=$v ;;
            U_FULL_SOC)     U_FULL_SOC=$v ;;
            U_SEEN_FULL)    U_SEEN_FULL=$v ;;
        esac
    done < "$USAGE_FILE"
}

usage_save() {
    local now=$1 tmp="$USAGE_FILE.tmp.$$"
    {
        echo "U_UNPLUG_TS=$U_UNPLUG_TS"
        echo "U_UNPLUG_SOT=$U_UNPLUG_SOT"
        echo "U_UNPLUG_SOC=$U_UNPLUG_SOC"
        echo "U_FULL_TS=$U_FULL_TS"
        echo "U_FULL_SOT=$U_FULL_SOT"
        echo "U_FULL_CHG_SEC=$U_FULL_CHG_SEC"
        echo "U_FULL_SOC=$U_FULL_SOC"
        echo "U_SEEN_FULL=$U_SEEN_FULL"
    } > "$tmp" 2>/dev/null && mv -f "$tmp" "$USAGE_FILE" 2>/dev/null || rm -f "$tmp" 2>/dev/null
    U_LAST_SAVE_TS=$now
}

usage_tick() {
    local now=$1 plg=$2 st_str=$3 scr_on=$4 dt=0 force_save=0
    CUR_SOC=0
    read_soc_fast || true

    # 首次初始化基准（开机未插电时若尚无记录，以当前为起点）
    if [ "$U_UNPLUG_TS" -eq 0 ] && [ "$plg" = "0" ]; then
        U_UNPLUG_TS=$now; U_UNPLUG_SOT=0; U_UNPLUG_SOC=$CUR_SOC; force_save=1
    fi
    if [ "$U_FULL_TS" -eq 0 ] && [ "$plg" = "0" ]; then
        U_FULL_TS=$now; U_FULL_SOT=0; U_FULL_CHG_SEC=0; U_FULL_SOC=$CUR_SOC; force_save=1
    fi

    if [ "$U_PREV_TS" -gt 0 ] && [ "$now" -gt "$U_PREV_TS" ]; then
        dt=$((now - U_PREV_TS))
    fi

    if [ "$plg" = "1" ]; then
        # 插电态：检测是否充满（status=Full 或 SOC>=99），并把插电时长计入 U_FULL_CHG_SEC 以免混入离电使用时间
        if [ "$st_str" = "Full" ] || [ "$CUR_SOC" -ge 99 ]; then
            U_SEEN_FULL=1
        fi
        if [ "$U_PREV_PLUG" = "1" ] && [ "$dt" -gt 0 ]; then
            U_FULL_CHG_SEC=$((U_FULL_CHG_SEC + dt))
        fi
        [ "$U_PREV_PLUG" = "0" ] && force_save=1
    else
        # 拔电边沿 (1 -> 0)：重置“上次拔电”基准；若本轮曾充满，同时重置“上次充满”基准
        if [ "$U_PREV_PLUG" = "1" ]; then
            U_UNPLUG_TS=$now
            U_UNPLUG_SOT=0
            U_UNPLUG_SOC=$CUR_SOC
            if [ "$U_SEEN_FULL" = "1" ]; then
                U_FULL_TS=$now
                U_FULL_SOT=0
                U_FULL_CHG_SEC=0
                U_FULL_SOC=$CUR_SOC
                U_SEEN_FULL=0
            fi
            force_save=1
            STATE_DIRTY=1
        elif [ "$U_PREV_PLUG" = "0" ] && [ "$scr_on" = "1" ] && [ "$U_PREV_SCR" = "1" ]; then
            # 仅在相邻两拍均亮屏且 dt<=30s 时累加亮屏时间，防止跨深度休眠误算
            if [ "$dt" -gt 0 ] && [ "$dt" -le 30 ]; then
                U_UNPLUG_SOT=$((U_UNPLUG_SOT + dt))
                U_FULL_SOT=$((U_FULL_SOT + dt))
            fi
        fi
    fi

    # NTP 校时时钟回拨自愈：防止开机早期墙上时钟回退导致计时归零卡住
    [ "$U_UNPLUG_TS" -gt "$now" ] && U_UNPLUG_TS=$now
    [ "$U_FULL_TS" -gt "$now" ] && U_FULL_TS=$now

    # 计算当前离电使用秒数（插电时冻结显示插电前累计值，不把充电耗时混入离电时间）
    if [ "$plg" != "1" ]; then
        USE_UNPLUG_SEC=0
        USE_FULL_SEC=0
        if [ "$U_UNPLUG_TS" -gt 0 ] && [ "$now" -ge "$U_UNPLUG_TS" ]; then
            USE_UNPLUG_SEC=$((now - U_UNPLUG_TS))
        fi
        if [ "$U_FULL_TS" -gt 0 ] && [ "$now" -ge "$U_FULL_TS" ]; then
            USE_FULL_SEC=$((now - U_FULL_TS - U_FULL_CHG_SEC))
            [ "$USE_FULL_SEC" -lt 0 ] && USE_FULL_SEC=0
        fi
    fi
    [ "$USE_UNPLUG_SEC" -lt "$U_UNPLUG_SOT" ] && USE_UNPLUG_SEC=$U_UNPLUG_SOT
    [ "$USE_FULL_SEC" -lt "$U_FULL_SOT" ] && USE_FULL_SEC=$U_FULL_SOT

    U_PREV_PLUG=$plg
    U_PREV_SCR=$scr_on
    U_PREV_TS=$now

    if [ "$force_save" = "1" ] || [ $((now - U_LAST_SAVE_TS)) -ge 300 ]; then
        usage_save "$now"
    fi
}


# ---- 零额外唤醒：按需记录真机运行采样（仅在 TH_DIAG_TRACE=1 时生效） ----
TRACE_LAST_TS=0
TRACE_PREV_SIG=""
TRACE_WRITES=0
TRACE_HDR="ts,plugged,scr,soc,vbat_mv,ibat_ma,chgtype,batt_t,shell_t,soc_t,th_lvl,prot,game,cv_phase,cv_tgt,cv_ceil,use_full_s,sot_full_s"
SHELL_TZ_FILE=""
_SHELL_TZ_PROBED=0
BLOG_HEAD_FILE=""
BLOG_CONTENT_FILE=""
_BLOG_PROBED=0
_BLOG_I_VBAT=0
_BLOG_I_IBAT=0
_BLOG_I_SHELL=0
_BLOG_I_CT=0

_probe_shell_tz() {
    [ "$_SHELL_TZ_PROBED" = "1" ] && return 0
    _SHELL_TZ_PROBED=1
    local z
    for z in /sys/class/thermal/thermal_zone*; do
        [ -r "$z/type" ] || continue
        if read_line "$z/type" && [ "$_r" = "shell_back" ] && [ -r "$z/temp" ]; then
            SHELL_TZ_FILE="$z/temp"
            return 0
        fi
    done
}

# 0-fork 缓存 oplus_chg battery_log_head 列号（兼容 PMX110 上 current_now=0 / chg_type 为空）
_probe_blog_cols() {
    [ "$_BLOG_PROBED" = "1" ] && return 0
    _BLOG_PROBED=1
    local d _hdr _i=0 _col _rest
    for d in /sys/devices/virtual/oplus_chg/battery /sys/class/oplus_chg/battery; do
        if [ -r "$d/battery_log_head" ] && [ -r "$d/battery_log_content" ]; then
            BLOG_HEAD_FILE="$d/battery_log_head"
            BLOG_CONTENT_FILE="$d/battery_log_content"
            break
        fi
    done
    [ -n "$BLOG_HEAD_FILE" ] || return 1
    read_line "$BLOG_HEAD_FILE" || return 1
    _rest="$_r,"
    while [ -n "$_rest" ]; do
        _col=${_rest%%,*}
        _rest=${_rest#*,}
        _i=$((_i + 1))
        case "$_col" in
            vbat_mv)     _BLOG_I_VBAT=$_i ;;
            ibat_ma)     _BLOG_I_IBAT=$_i ;;
            shell_temp)  _BLOG_I_SHELL=$_i ;;
            charge_type) _BLOG_I_CT=$_i ;;
        esac
    done
}

_read_blog_diag() {
    _bd_vb="" ; _bd_ib="" ; _bd_sh="" ; _bd_ct=""
    _probe_blog_cols
    [ -n "$BLOG_CONTENT_FILE" ] || return 1
    read_line "$BLOG_CONTENT_FILE" || return 1
    local _i=0 _col _rest="$_r,"
    while [ -n "$_rest" ]; do
        _col=${_rest%%,*}
        _rest=${_rest#*,}
        _i=$((_i + 1))
        [ "$_i" = "$_BLOG_I_VBAT" ]  && _bd_vb=$_col
        [ "$_i" = "$_BLOG_I_IBAT" ]  && _bd_ib=$_col
        [ "$_i" = "$_BLOG_I_SHELL" ] && _bd_sh=$_col
        [ "$_i" = "$_BLOG_I_CT" ]    && _bd_ct=$_col
    done
    return 0
}

diag_trace_tick() {
    [ "${TH_DIAG_TRACE:-0}" = "1" ] || return 0
    local now=$1 plg=$2 scr=$3
    local sig="${plg}|${scr}|${LEVEL}|${PROTECT}|${CUR_GAME}"
    local min_int=60
    [ "$scr" = "0" ] && [ "$plg" = "0" ] && min_int=300
    if [ "$sig" = "$TRACE_PREV_SIG" ] && [ $((now - TRACE_LAST_TS)) -lt "$min_int" ]; then
        return 0
    fi
    TRACE_PREV_SIG=$sig
    TRACE_LAST_TS=$now

    # 0-fork 优先从 oplus battery_log_content 读取真实单芯电压/电流/壳温/协议，sysfs 作兜底
    local vb=0 ib=0 sh_t=0 ct="-" _f
    if _read_blog_diag; then
        case "$_bd_vb" in ''|*[!0-9]*) ;; *) vb=$_bd_vb ;; esac
        case "$_bd_ib" in ''|*[!0-9-]*|*-?*-*|-) ;; *) ib=$_bd_ib ;; esac
        case "$_bd_sh" in ''|*[!0-9-]*) ;; *)
            sh_t=$_bd_sh
            [ "$sh_t" -gt 1000 ] && sh_t=$((sh_t / 100))
            ;;
        esac
        if [ "$plg" = "1" ] && [ -n "$_bd_ct" ] && [ "$_bd_ct" != "Unknown" ] && [ "$_bd_ct" != "None" ]; then
            case "$_bd_ct" in
                1)  ct="SDP" ;;
                2)  ct="DCP" ;;
                3)  ct="CDP" ;;
                4)  ct="VOOC" ;;
                5)  ct="SVOOC" ;;
                6)  ct="QC" ;;
                7)  ct="PD" ;;
                10) ct="PPS" ;;
                15) ct="UFCS" ;;
                *)  ct=$_bd_ct ;;
            esac
        fi
    fi
    if [ "$vb" -eq 0 ] && read_line /sys/class/power_supply/battery/voltage_now; then
        case "$_r" in ''|*[!0-9]*) ;; *)
            vb=$_r
            [ "$vb" -gt 100000 ] && vb=$((vb / 1000))
            ;;
        esac
    fi
    if [ "$ib" = "0" ] && read_line /sys/class/power_supply/battery/current_now; then
        case "$_r" in
            ''|*[!0-9-]*|*-?*-*|-) ;;
            -*)
                ib=${_r#-}
                [ "$ib" -gt 100000 ] && ib=$((ib / 1000))
                ib="-$ib"
                ;;
            *)
                ib=$_r
                [ "$ib" -gt 100000 ] && ib=$((ib / 1000))
                ;;
        esac
    fi
    if [ "$sh_t" -eq 0 ]; then
        _probe_shell_tz
        if [ -n "$SHELL_TZ_FILE" ] && read_line "$SHELL_TZ_FILE"; then
            case "$_r" in ''|*[!0-9]*) ;; *)
                sh_t=$_r
                [ "$sh_t" -gt 1000 ] && sh_t=$((sh_t / 100))
                ;;
            esac
        fi
    fi
    if [ "$plg" = "1" ] && [ "$ct" = "-" ]; then
        for _f in /sys/devices/virtual/oplus_chg/usb/chg_type /sys/class/oplus_chg/usb/chg_type; do
            if read_line "$_f" && [ -n "$_r" ]; then ct=$_r; break; fi
        done
    fi

    local cv_ph="idle" cv_tgt=0 cv_ceil=0 _sk _sv
    if [ "$plg" = "1" ] && [ -r "$LOGDIR/.state" ]; then
        while IFS='=' read -r _sk _sv || [ -n "$_sk" ]; do
            case "$_sk" in
                PHASE)      cv_ph=$_sv ;;
                TARGET_MA)  cv_tgt=$_sv ;;
                CEILING_MA) cv_ceil=$_sv ;;
            esac
        done < "$LOGDIR/.state"
    fi

    # 若表头版本升级或文件为空，写入最新表头
    local _cur_hdr=""
    [ -s "$TRACE_FILE" ] && read_line "$TRACE_FILE" && _cur_hdr=$_r
    if [ "$_cur_hdr" != "$TRACE_HDR" ]; then
        printf '%s\n' "$TRACE_HDR" > "$TRACE_FILE" 2>/dev/null
    fi
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
        "$now" "$plg" "$scr" "${CUR_SOC:-0}" "$vb" "$ib" "$ct" \
        "${ST_BATT:-0}" "$sh_t" "${ST_SOC:-0}" \
        "${LEVEL:-0}" "${PROTECT:-0}" "${CUR_GAME:--}" "$cv_ph" "$cv_tgt" "$cv_ceil" \
        "${USE_FULL_SEC:-0}" "${U_FULL_SOT:-0}" >> "$TRACE_FILE" 2>/dev/null
    TRACE_WRITES=$((TRACE_WRITES + 1))
    if [ $((TRACE_WRITES % 50)) -eq 0 ]; then
        local _lc
        _lc=$(wc -l < "$TRACE_FILE" 2>/dev/null || echo 0)
        case "$_lc" in ''|*[!0-9]*) _lc=0 ;; esac
        if [ "$_lc" -gt 1600 ]; then
            { head -n 1 "$TRACE_FILE"; tail -n 1200 "$TRACE_FILE"; } > "$TRACE_FILE.tmp.$$" 2>/dev/null && mv -f "$TRACE_FILE.tmp.$$" "$TRACE_FILE" 2>/dev/null || rm -f "$TRACE_FILE.tmp.$$" 2>/dev/null
        fi
    fi
}

write_state() {
    local now=$1 stage="none" _dn _drop_n=0 _x tmp="$STATE_FILE.tmp.$$"
    if [ "$PROTECT" -eq 2 ]; then stage="full"
    elif [ "$PROTECT" -eq 1 ]; then stage="soft"; fi
    soc_drop_names
    _dn=$_SOC_DROP_NAMES
    _drop_n=$_SOC_DROP_COUNT
    {
        echo "TICK=$now"
        echo "LEVEL=$LEVEL"
        echo "PROTECT=$PROTECT"
        echo "STAGE=$stage"
        echo "GAME=$CUR_GAME"
        echo "BATT=${ST_BATT:-0}"
        echo "SOC=${ST_SOC:-0}"
        echo "HOTTEST=$([ -n "$SNAP_HOT" ] && echo "$SNAP_HOT $((SNAP_SOC / 1000))℃")"
        echo "SOCDN=$_drop_n"
        echo "SOCDROP=$_dn"
        echo "LIMB=$LIM_B"
        echo "LIMS=$LIM_S"
        echo "PLUGGED=${plugged:-0}"
        echo "HORAE=${HORAE_APPLIED:-}"
        echo "NSHELL=$NODE_SHELL"
        echo "NGAMEOPT=$NODE_GAMEOPT"
        echo "GAMES_N=${GAMES_N:-0}"
        echo "USE_UNPLUG_SEC=${USE_UNPLUG_SEC:-0}"
        echo "SOT_UNPLUG_SEC=${U_UNPLUG_SOT:-0}"
        echo "UNPLUG_SOC=${U_UNPLUG_SOC:-0}"
        echo "USE_FULL_SEC=${USE_FULL_SEC:-0}"
        echo "SOT_FULL_SEC=${U_FULL_SOT:-0}"
        echo "FULL_SOC=${U_FULL_SOC:-0}"
    } > "$tmp" 2>/dev/null && mv -f "$tmp" "$STATE_FILE" 2>/dev/null || rm -f "$tmp" 2>/dev/null
    LAST_STATE_TS=$now
    STATE_DIRTY=0
}

cleanup_exit() {
    trap '' TERM INT HUP EXIT USR1
    [ -n "$_nap_pid" ] && kill "$_nap_pid" 2>/dev/null
    [ "$LEVEL" != "0" ] && apply_level 0 "(守护退出)"
    if [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; then
        th_restore_system_state "$MODDIR" 1
        th_unmount_vendor_mounts "$MODDIR"
        th_log "模块已禁用或待卸载，已还原系统温控、Horae 与原厂配置挂载"
    fi
    usage_save "$(date +%s)"
    rm -f "$STATE_FILE" "$STATE_FILE.tmp."* 2>/dev/null
    th_lock_release
    exit 0
}

trap cleanup_exit TERM INT HUP EXIT

# ================= 初始化 =================
ensure_th_conf
th_conf_read "$CONF"
if [ "${TH_CONF_MIGRATED:-0}" = "1" ]; then
    th_conf_write_atomic "$CONF" 2>/dev/null && th_log "配置已平滑升级(v1->v2): 充电 SoC 保护线 92℃ -> ${TH_SOC_LIMIT_CHARGE}℃（防瞬时毛刺误触）"
fi
read_games
read_camera
detect_backlight || true
usage_load
[ -e "$TEMP_NODE" ] && NODE_SHELL=1 || NODE_SHELL=0
[ -e "$CPUFREQ_NODE" ] && NODE_GAMEOPT=1 || NODE_GAMEOPT=0
find_soc_zones
LAST_SIG=$(file_sig)
rotate_th_log

if [ "$TH_ENABLE" != "1" ]; then
    th_log "TH_ENABLE=0，温控守护已关闭并保持系统默认温控"
    apply_level 0 "(已禁用)"
    setprop "$TH_HORAE_PROP" 1 2>/dev/null || true
    setprop ctl.start "$TH_HORAE_SVC" 2>/dev/null || true
    exit 0
fi

th_log "=== thermald 启动 === pid=$$ | shell-temp=$NODE_SHELL game_opt=$NODE_GAMEOPT | 背光节点:${BL_NODE:-无} | SoC温区:${SOC_ZONE_N}个 | 游戏:${GAMES_N}个"
if [ "$TH_HORAE_ENABLE" = "1" ]; then
    enforce_horae_off
    HORAE_APPLIED="0"
fi

# ================= 主循环 =================
PROTECT=0; PROTECT_SINCE=0
OVER_HITS=0; UNDER_HITS=0
tick=0; CUR_GAME=""; DET_GAME=""; LIM_B=0; LIM_S=0; raw_want=0
ST_BATT=0; ST_SOC=0; SNAP_BATT=0; SNAP_SOC=0; SNAP_SOC2=0; SNAP_HOT=""; SNAP_HOTF=""
plugged=0; STATE_DIRTY=1; LAST_STATE_TS=0; LAST_HORAE_TS=0; LAST_SOC_IDLE_TS=0; LAST_ZONE_TS=0

while :; do
    [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ] && cleanup_exit

    tick=$((tick + 1))
    now=$(date +%s)

    [ $((tick % 30)) -eq 1 ] && rotate_th_log

    # 定期检查配置热重载（工作态每拍，空闲态每 2 拍）
    if [ "$LEVEL" -gt 0 ] || [ "$((tick % 6))" -eq 1 ] || [ "$_wake_now" = "1" ]; then
        sig=$(file_sig)
        if [ -n "$sig" ] && [ "$sig" != "$LAST_SIG" ]; then
            LAST_SIG=$sig
            th_conf_read "$CONF"
            read_games
            read_camera
            find_soc_zones
            LAST_ZONE_TS=$now
            STATE_DIRTY=1
            if [ "$TH_ENABLE" != "1" ]; then
                th_log "检测到 TH_ENABLE=0，恢复系统默认并退出"
                apply_level 0 "(热关闭)"
                setprop "$TH_HORAE_PROP" 1 2>/dev/null || true
                setprop ctl.start "$TH_HORAE_SVC" 2>/dev/null || true
                cleanup_exit
            fi
            [ "$TH_HORAE_ENABLE" = "1" ] && enforce_horae_off && LAST_HORAE_TS=$now
            th_log "配置热重载: 游戏 ${GAMES_N}个 | 保护线 游戏 ${TH_BATT_LIMIT_GAME}℃/${TH_SOC_LIMIT_GAME}℃ 充电 ${TH_BATT_LIMIT_CHARGE}℃/${TH_SOC_LIMIT_CHARGE}℃"
        fi
    fi

    # 0-fork 读取电池状态与插电状态
    read_line "$BATT_STATUS" && stat=$_r || stat=""
    plugged=0
    is_plugged "$stat" && plugged=1

    # 息屏深度空闲快速路径：未插电 + 已息屏 + 未在游戏/保护态 -> 零游戏/温区扫描，15s 深度休眠
    if [ "$plugged" = "0" ] && [ "$PROTECT" -eq 0 ] && is_screen_off_fast; then
        usage_tick "$now" 0 "$stat" 0
        [ "$LEVEL" != "0" ] && apply_level 0 "(息屏休眠)"
        CUR_GAME=""
        if [ "$TH_HORAE_ENABLE" = "1" ] && [ $((now - LAST_HORAE_TS)) -ge 300 ]; then
            enforce_horae_off
            LAST_HORAE_TS=$now
        fi
        if [ "$STATE_DIRTY" = "1" ] || [ $((now - LAST_STATE_TS)) -ge 300 ]; then
            read_batt_tenth || true
            ST_BATT="${SNAP_BATT:-0}"
            write_state "$now"
        fi
        diag_trace_tick "$now" 0 0
        nap 15
        continue
    fi

    _scr_now=1
    is_screen_off_fast && _scr_now=0
    usage_tick "$now" "$plugged" "$stat" "$_scr_now"

    # 每 5 分钟重扫一次温区列表（防止热插拔或温区变化）
    if [ $((now - LAST_ZONE_TS)) -ge 300 ]; then
        find_soc_zones
        LAST_ZONE_TS=$now
    fi

    # 期望模式判定（仅亮屏且未充电时扫描游戏进程）
    want=0; game=""
    if [ "$TH_GAME_BOOST" = "1" ] && [ -n "$GAMES" ]; then
        if [ "$plugged" = "0" ] || [ "$TH_GAME_WHILE_CHARGING" = "1" ]; then
            if detect_game "$now"; then
                game=$DET_GAME
                want=2
            fi
        fi
    fi
    chg_full_idle=0
    if [ "$want" = "0" ] && [ "$TH_CHARGE_BOOST" = "1" ] && [ "$plugged" = "1" ]; then
        if is_charge_full_idle "$stat"; then
            chg_full_idle=1
        else
            want=1
        fi
    fi

    cam_now=0
    if [ "$TH_HORAE_ENABLE" = "1" ] && [ "$want" -gt 0 ] && camera_active "$now"; then
        cam_now=1
        want=0; game=""
    fi
    raw_want=$want

    # 仅在工作态/保护态每拍扫 SoC 温区；亮屏空闲态每 30s 刷新一次供 WebUI 显示
    if [ "$raw_want" -gt 0 ] || [ "$PROTECT" -ne 0 ]; then
        snap_temps 1
    elif [ $((now - LAST_SOC_IDLE_TS)) -ge 30 ] || [ "$STATE_DIRTY" = "1" ]; then
        snap_temps 1
        LAST_SOC_IDLE_TS=$now
    else
        snap_temps 0
    fi
    bt=$SNAP_BATT
    st=$SNAP_SOC

    if [ "$raw_want" = "2" ]; then
        LIM_B=$TH_BATT_LIMIT_GAME; LIM_S=$TH_SOC_LIMIT_GAME
    else
        LIM_B=$TH_BATT_LIMIT_CHARGE; LIM_S=$TH_SOC_LIMIT_CHARGE
    fi

    if [ "$raw_want" -eq 0 ]; then
        [ "$PROTECT" -ne 0 ] && th_log "离开受保护模式，过温保护状态已清除" && STATE_DIRTY=1
        PROTECT=0; OVER_HITS=0; UNDER_HITS=0
    elif [ -z "$bt" ]; then
        UNDER_HITS=0
        OVER_HITS=$((OVER_HITS + 1))
        if [ "$PROTECT" -lt 2 ] && [ "$OVER_HITS" -ge "$TH_PROTECT_HITS" ]; then
            PROTECT=2; PROTECT_SINCE=$now; STATE_DIRTY=1
            th_log "电池温度读取失败，安全起见回退系统默认温控"
        fi
    else
        over_batt=0; over_soc=0; over=0; _need_over=$TH_PROTECT_HITS
        [ "$bt" -ge $((LIM_B * 10)) ] && over_batt=1
        [ "$st" -ge $((LIM_S * 1000)) ] && over_soc=1
        [ "$over_batt" -eq 1 ] || [ "$over_soc" -eq 1 ] && over=1
        # 充电态仅 SoC 瞬时越线且电池温度安全(<45℃)时，加倍连续命中防抖，避免 MT6995 短毛刺掀翻快充引起 BUS_DROP
        if [ "$raw_want" = "1" ] && [ "$over_batt" -eq 0 ] && [ "$over_soc" -eq 1 ] && [ "$bt" -lt 450 ]; then
            _need_over=$((TH_PROTECT_HITS * 2))
        fi
        if [ "$over" -eq 1 ]; then
            UNDER_HITS=0
            OVER_HITS=$((OVER_HITS + 1))
            if [ "$PROTECT" -eq 0 ] && [ "$OVER_HITS" -ge "$_need_over" ]; then
                PROTECT_SINCE=$now; STATE_DIRTY=1
                if [ "$TH_PROTECT_SOFT_FIRST" = "1" ] && [ "$raw_want" = "2" ]; then
                    PROTECT=1
                    th_log "过温轻降档: 电池 $(fmt_tenth "$bt")℃ SoC $((st / 1000))℃ 越线(${LIM_B}℃/${LIM_S}℃)，先恢复CPU限频"
                else
                    PROTECT=2
                    th_log "过温保护: 电池 $(fmt_tenth "$bt")℃ SoC $((st / 1000))℃ 越线(${LIM_B}℃/${LIM_S}℃)，回退系统默认温控"
                fi
            elif [ "$PROTECT" -eq 1 ] \
                 && [ $((now - PROTECT_SINCE)) -ge "$TH_PROTECT_HOLD" ] \
                 && [ "$OVER_HITS" -ge $((TH_PROTECT_HITS * 2)) ]; then
                PROTECT=2; STATE_DIRTY=1
                th_log "轻降档后仍持续超温，完全回退系统默认温控"
            fi
        else
            OVER_HITS=0
            if [ "$PROTECT" -ne 0 ]; then
                if [ "$bt" -le $(( (LIM_B - TH_BATT_HYST) * 10 )) ] \
                   && [ "$st" -le $(( (LIM_S - TH_SOC_HYST) * 1000 )) ]; then
                    UNDER_HITS=$((UNDER_HITS + 1))
                    if [ "$UNDER_HITS" -ge "$TH_RELEASE_HITS" ] \
                       && [ $((now - PROTECT_SINCE)) -ge "$TH_PROTECT_HOLD" ]; then
                        th_log "温度已回落: 电池 $(fmt_tenth "$bt")℃ SoC $((st / 1000))℃，恢复解放"
                        PROTECT=0; UNDER_HITS=0; STATE_DIRTY=1
                    fi
                else
                    UNDER_HITS=0
                fi
            fi
        fi
    fi

    if [ "$PROTECT" -eq 2 ]; then
        lvl=0
    elif [ "$PROTECT" -eq 1 ]; then
        lvl=3
    else
        lvl=$want
    fi

    note=""; CUR_GAME=""
    [ "$want" = "2" ] && [ "$PROTECT" -eq 0 ] && { note="[$game]"; CUR_GAME="$game"; }
    [ "$cam_now" = "1" ] && note="(相机前台保护)"
    [ "$chg_full_idle" = "1" ] && [ "$LEVEL" -gt 0 ] && note="(满电待机)"
    [ "$PROTECT" -eq 1 ] && note="(过温轻降档)"
    [ "$PROTECT" -eq 2 ] && note="(过温保护)"
    apply_level "$lvl" "$note"

    # 工作态每 2 拍(4s)重申一次 shell-temp 与温控服务，降低冗余写入同时防系统重置
    case "$lvl" in
        1|2|3)
            if [ $((tick % 2)) -eq 0 ] || [ "$STATE_DIRTY" = "1" ]; then
                set_shell_temp "$FAKE_TEMP" >/dev/null 2>&1
                stop_thermal_svcs
                [ "$lvl" = "2" ] && set_cpufreq 1
            fi
            ;;
    esac

    # Horae 周期巡检节流（工作态每 30s，空闲态每 60s）
    if [ "$TH_HORAE_ENABLE" = "1" ]; then
        _h_int=60
        [ "$lvl" -gt 0 ] && _h_int=30
        if [ $((now - LAST_HORAE_TS)) -ge "$_h_int" ] || [ "$STATE_DIRTY" = "1" ]; then
            enforce_horae_off
            LAST_HORAE_TS=$now
        fi
        if [ "$cam_now" = "1" ] || [ "$PROTECT" -eq 2 ]; then
            HORAE_APPLIED="1"
        else
            HORAE_APPLIED="0"
        fi
    else
        if [ -n "$HORAE_APPLIED" ]; then
            setprop "$TH_HORAE_PROP" 1 2>/dev/null || true
            setprop ctl.start "$TH_HORAE_SVC" 2>/dev/null || true
            HORAE_APPLIED=""
            STATE_DIRTY=1
        fi
    fi

    ST_BATT="${bt:-0}"; ST_SOC="${st:-0}"

    # 状态文件按需落盘：工作态每拍写，空闲态每 30s 或状态变更时写
    if [ "$raw_want" -gt 0 ] || [ "$PROTECT" -ne 0 ] || [ "$STATE_DIRTY" = "1" ] || [ $((now - LAST_STATE_TS)) -ge 30 ]; then
        write_state "$now"
    fi

    diag_trace_tick "$now" "$plugged" "$_scr_now"

    if [ "$raw_want" -gt 0 ] || [ "$PROTECT" -ne 0 ] || [ "$cam_now" = "1" ]; then
        nap 2
    elif [ "$chg_full_idle" = "1" ] && [ "$_scr_now" = "0" ]; then
        nap 15
    else
        nap 8
    fi
done
