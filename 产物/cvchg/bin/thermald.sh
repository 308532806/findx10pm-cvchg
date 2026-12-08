#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"
# ============================================================================
# thermald.sh — 集成动态温控、游戏性能解放与 Horae 协同守护进程
#   - 游戏前台 (GAME_BOOST=1): 停温控服务 + shell-temp=40000 + game_opt=1
#   - 充电协同 (CHARGE_BOOST=1): 停温控服务 + shell-temp=40000 (协助 cvchg UFCS/PPS 控充)
#   - 相机前台 (HORAE_ENABLE=1): 自动回退 LEVEL=0 防录像过热掉帧
#   - 过温分级保护: 游戏先轻降档 (LEVEL=3) 再完全恢复 (LEVEL=0)
#   - 零冲突保证: 绝不触碰 /proc/oplus-votable/* 与 thermal_zone*/emul_temp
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

BATT_STATUS="/sys/class/power_supply/battery/status"
BATT_TEMP="/sys/class/power_supply/battery/temp"
TEMP_NODE="/proc/shell-temp"
CPUFREQ_NODE="/proc/game_opt/disable_cpufreq_limit"
USB_ONLINE="/sys/class/power_supply/usb/online"
AC_ONLINE="/sys/class/power_supply/ac/online"
WLS_ONLINE="/sys/class/power_supply/wireless/online"

FAKE_TEMP=40000
DUMPSYS_TTL=4

th_log() {
    printf '[%s] %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null
}

# ---- 单实例锁 ----
th_lock_acquire() {
    local try=0 opid=""
    while [ "$try" -lt 3 ]; do
        if mkdir "$LOCKD" 2>/dev/null; then
            printf '%s\n' "$$" > "$LOCKD/pid" 2>/dev/null
            return 0
        fi
        opid=$(cat "$LOCKD/pid" 2>/dev/null | tr -d ' \t\r\n')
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
    opid=$(cat "$LOCKD/pid" 2>/dev/null | tr -d ' \t\r\n')
    [ "$opid" = "$$" ] && rm -rf "$LOCKD" 2>/dev/null
}

if ! th_lock_acquire; then
    exit 0
fi

_nap_pid=""
nap() {
    sleep "$1" &
    _nap_pid=$!
    wait "$_nap_pid" 2>/dev/null
    _nap_pid=""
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
        printf '# 每行添加一个游戏包名（保存后自动热加载）\n' > "$GAME_CONFIG"
        chmod 0644 "$GAME_CONFIG" 2>/dev/null
    }
}

read_games() {
    GAMES=$(tr -d '\r' 2>/dev/null < "$GAME_CONFIG" | sed -e 's/#.*//' -e 's/[[:space:]]//g' | grep -v '^$')
    GAMES_N=$(echo $GAMES | wc -w | tr -d ' ')
}

read_camera() {
    CAMERA_PKGS=$(tr -d '\r' 2>/dev/null < "$CAMERA_LIST" | sed -e 's/#.*//' -e 's/[[:space:]]//g' | grep -v '^$')
}

rotate_th_log() {
    local n
    [ -f "$LOG_FILE" ] || return 0
    n=$(wc -l < "$LOG_FILE" 2>/dev/null | tr -d ' ')
    if [ "${n:-0}" -gt "${TH_LOG_MAX_LINES:-150}" ]; then
        tail -n "${TH_LOG_MAX_LINES:-150}" "$LOG_FILE" > "$LOG_FILE.tmp.$$" 2>/dev/null && mv -f "$LOG_FILE.tmp.$$" "$LOG_FILE" 2>/dev/null
    fi
}

read_batt_tenth() {
    local t
    t=$(tr -d ' \t\r\n' 2>/dev/null < "$BATT_TEMP")
    [ -z "$t" ] && t=$(tr -d ' \t\r\n' 2>/dev/null < /sys/class/power_supply/bms/temp)
    case "$t" in ''|*[!0-9]*) return ;; esac
    [ "$t" -gt 1000 ] && t=$((t / 100))
    echo "$t"
}

SOC_DROP=""
HOT_PREV_F=""
HOT_PREV_V=""
HOT_STUCK=0

find_soc_zones() {
    local z ty _em
    SOC_TEMP_FILES=""
    SOC_SKIPPED=0
    if [ "$TH_SOC_FILTER" != "1" ]; then
        SOC_DROP=""
        HOT_STUCK=0
    fi
    for z in /sys/class/thermal/thermal_zone*; do
        [ -d "$z" ] || continue
        ty=$(cat "$z/type" 2>/dev/null)
        [ -n "$ty" ] || continue
        case ",$TH_SOC_IGNORE," in *",$ty,"*) continue ;; esac
        if ! th_zone_is_temp "$ty"; then
            case "$ty" in cpu*|gpu*) SOC_SKIPPED=$((SOC_SKIPPED + 1)) ;; esac
            continue
        fi
        if [ "$TH_SOC_FILTER" = "1" ] && [ -f "$z/emul_temp" ]; then
            _em=$(cat "$z/emul_temp" 2>/dev/null)
            case "$_em" in
                ''|*[!0-9]*|0) ;;
                *)
                    case " $SOC_DROP " in *" $z "*) ;; *) SOC_DROP="$SOC_DROP $z" ;; esac
                    continue
                    ;;
            esac
        fi
        SOC_TEMP_FILES="$SOC_TEMP_FILES $z/temp"
    done
    SOC_ZONE_N=$(echo $SOC_TEMP_FILES | wc -w | tr -d ' ')
}

snap_temps() {
    local _retry=0 f z t _need_hits
    SNAP_BATT=$(read_batt_tenth)
    while [ "$_retry" -lt 3 ]; do
        SNAP_SOC=0; SNAP_SOC2=0; SNAP_HOT=""; SNAP_HOTF=""
        for f in $SOC_TEMP_FILES; do
            z="${f%/temp}"
            if [ "$TH_SOC_FILTER" = "1" ]; then
                case " $SOC_DROP " in *" $z "*) continue ;; esac
            fi
            t=$(cat "$f" 2>/dev/null)
            case "$t" in ''|*[!0-9]*) continue ;; esac
            [ "$t" -lt $((TH_SOC_MIN_VALID * 1000)) ] && continue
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
                    th_log "温区 $(cat "$SNAP_HOTF/type" 2>/dev/null) 连续 ${HOT_STUCK} 次恒为 $((SNAP_SOC / 1000))℃(阈值/卡死节点), 已剔除"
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
    [ -n "$SNAP_HOTF" ] && SNAP_HOT=$(cat "$SNAP_HOTF/type" 2>/dev/null)
}

soc_drop_names() {
    local _z _n
    [ "$TH_SOC_FILTER" = "1" ] || return 0
    for _z in $SOC_DROP; do
        _n=$(cat "$_z/type" 2>/dev/null)
        [ -n "$_n" ] && printf '%s ' "$_n"
    done
}

fmt_tenth() { echo "$(($1 / 10)).$(($1 % 10))"; }

FG_CACHE=""; FG_TS=0; SCREEN_CACHE=""; SCR_TS=0

fg_pkg_dumpsys() {
    local now
    now=$(date +%s)
    if [ $((now - FG_TS)) -ge "$DUMPSYS_TTL" ]; then
        FG_CACHE=$(dumpsys activity activities 2>/dev/null | grep -E 'topResumedActivity|mResumedActivity|ResumedActivity' \
            | sed -n 's/.* u[0-9]* \([A-Za-z0-9_.]*\)\/.*/\1/p' | sort -u)
        FG_TS=$now
    fi
    [ -n "$FG_CACHE" ] && echo "$FG_CACHE"
}

screen_awake() {
    local now w
    now=$(date +%s)
    if [ $((now - SCR_TS)) -ge 2 ]; then
        w=$(dumpsys power 2>/dev/null | grep -m1 -o 'mWakefulness=[A-Za-z]*')
        SCREEN_CACHE="$w"
        SCR_TS=$now
    fi
    [ -z "$SCREEN_CACHE" ] || [ "$SCREEN_CACHE" = "mWakefulness=Awake" ]
}

detect_game() {
    local pkg pids pid fg cs skip_dump
    [ -n "$GAMES" ] || return 1
    for pkg in $GAMES; do
        pids=$(pidof "$pkg" 2>/dev/null)
        [ -n "$pids" ] || continue
        fg=0; cs=""; skip_dump=0
        for pid in $pids; do
            cs=$(cat "/proc/$pid/cpuset" 2>/dev/null)
            case "$cs" in
                */top-app*) fg=1; break ;;
                */background*|*/restricted*) skip_dump=1 ;;
            esac
        done
        if [ "$fg" = 0 ] && [ "$skip_dump" = 0 ]; then
            fg_pkg_dumpsys | grep -qxF "$pkg" && fg=1
        fi
        if [ "$fg" = 1 ] && screen_awake; then
            echo "$pkg"
            return 0
        fi
    done
    return 1
}

camera_active() {
    local _c _cpids _cp _cfg _cskip _ccs
    [ -n "$CAMERA_PKGS" ] || return 1
    for _c in $CAMERA_PKGS; do
        _cpids=$(pidof "$_c" 2>/dev/null)
        [ -n "$_cpids" ] || continue
        _cfg=0; _cskip=0
        for _cp in $_cpids; do
            _ccs=$(cat "/proc/$_cp/cpuset" 2>/dev/null)
            case "$_ccs" in
                */top-app*) _cfg=1; break ;;
                */background*|*/restricted*) _cskip=1 ;;
            esac
        done
        if [ "$_cfg" = 0 ] && [ "$_cskip" = 0 ]; then
            fg_pkg_dumpsys | grep -qxF "$_c" && _cfg=1
        fi
        if [ "$_cfg" = 1 ] && screen_awake; then
            return 0
        fi
    done
    return 1
}

is_plugged() {
    local _onf
    case "$1" in
        Charging|Full|"Not charging") return 0 ;;
    esac
    for _onf in "$USB_ONLINE" "$AC_ONLINE" "$WLS_ONLINE" /sys/class/oplus_chg/usb/online /sys/class/oplus_chg/wireless/online; do
        [ "$(cat "$_onf" 2>/dev/null)" = "1" ] && return 0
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
    local s
    [ -s "$STOPPED_FILE" ] || return 0
    while IFS= read -r s || [ -n "$s" ]; do
        [ -n "$s" ] || continue
        if [ "$(getprop "init.svc.$s" 2>/dev/null)" != "running" ]; then
            setprop ctl.start "$s" 2>/dev/null && th_log "已恢复温控服务: $s"
        fi
    done < "$STOPPED_FILE"
    : > "$STOPPED_FILE"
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
}

file_sig() {
    stat -c '%Y.%s' "$CONF" "$GAME_CONFIG" "$CAMERA_LIST" 2>/dev/null | tr '\n' ' '
}

write_state() {
    local stage="none" _dn _drop_n tmp="$STATE_FILE.tmp.$$"
    if [ "$PROTECT" -eq 2 ]; then stage="full"
    elif [ "$PROTECT" -eq 1 ]; then stage="soft"; fi
    _dn=$(soc_drop_names)
    _dn=${_dn% }
    _drop_n=$(echo $_dn | wc -w | tr -d ' ')
    {
        echo "TICK=$(date +%s)"
        echo "LEVEL=$LEVEL"
        echo "PROTECT=$PROTECT"
        echo "STAGE=$stage"
        echo "GAME=$CUR_GAME"
        echo "BATT=${ST_BATT:-0}"
        echo "SOC=${ST_SOC:-0}"
        echo "HOTTEST=$([ -n "$SNAP_HOT" ] && echo "$SNAP_HOT $((SNAP_SOC / 1000))℃")"
        echo "SOCDN=${_drop_n:-0}"
        echo "SOCDROP=$_dn"
        echo "LIMB=$LIM_B"
        echo "LIMS=$LIM_S"
        echo "PLUGGED=${plugged:-0}"
        echo "HORAE=${HORAE_APPLIED:-}"
        echo "NSHELL=$NODE_SHELL"
        echo "NGAMEOPT=$NODE_GAMEOPT"
        echo "GAMES_N=${GAMES_N:-0}"
    } > "$tmp" 2>/dev/null && mv -f "$tmp" "$STATE_FILE" 2>/dev/null || rm -f "$tmp" 2>/dev/null
}

cleanup_exit() {
    trap '' TERM INT HUP EXIT
    [ -n "$_nap_pid" ] && kill "$_nap_pid" 2>/dev/null
    [ "$LEVEL" != "0" ] && apply_level 0 "(守护退出)"
    if [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; then
        th_restore_system_state "$MODDIR" 1
        th_unmount_vendor_mounts "$MODDIR"
        th_log "模块已禁用或待卸载，已还原系统温控、Horae 与原厂配置挂载"
    fi
    rm -f "$STATE_FILE" "$STATE_FILE.tmp."* 2>/dev/null
    th_lock_release
    exit 0
}

trap cleanup_exit TERM INT HUP EXIT

# ================= 初始化 =================
ensure_th_conf
th_conf_read "$CONF"
read_games
read_camera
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

th_log "=== thermald 启动 === pid=$$ | shell-temp=$NODE_SHELL game_opt=$NODE_GAMEOPT | SoC温区:${SOC_ZONE_N}个 | 游戏:${GAMES_N}个"
if [ "$TH_HORAE_ENABLE" = "1" ]; then
    enforce_horae_off
    HORAE_APPLIED="0"
fi

# ================= 主循环 =================
PROTECT=0; PROTECT_SINCE=0
OVER_HITS=0; UNDER_HITS=0
tick=0; CUR_GAME=""; LIM_B=0; LIM_S=0; raw_want=0; ST_BATT=0; ST_SOC=0; plugged=0

while :; do
    [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ] && cleanup_exit

    tick=$((tick + 1))
    [ $((tick % 20)) -eq 1 ] && rotate_th_log
    [ $((tick % 90)) -eq 1 ] && find_soc_zones

    sig=$(file_sig)
    if [ -n "$sig" ] && [ "$sig" != "$LAST_SIG" ]; then
        LAST_SIG=$sig
        th_conf_read "$CONF"
        read_games
        read_camera
        find_soc_zones
        if [ "$TH_ENABLE" != "1" ]; then
            th_log "检测到 TH_ENABLE=0，恢复系统默认并退出"
            apply_level 0 "(热关闭)"
            setprop "$TH_HORAE_PROP" 1 2>/dev/null || true
            setprop ctl.start "$TH_HORAE_SVC" 2>/dev/null || true
            cleanup_exit
        fi
        th_log "配置热重载: 游戏 ${GAMES_N}个 | 保护线 游戏 ${TH_BATT_LIMIT_GAME}℃/${TH_SOC_LIMIT_GAME}℃ 充电 ${TH_BATT_LIMIT_CHARGE}℃/${TH_SOC_LIMIT_CHARGE}℃"
    fi

    stat=$(tr -d '\r\n' 2>/dev/null < "$BATT_STATUS")
    snap_temps
    bt=$SNAP_BATT
    st=$SNAP_SOC

    plugged=0
    is_plugged "$stat" && plugged=1

    want=0; game=""
    if [ "$TH_GAME_BOOST" = "1" ] && [ -n "$GAMES" ]; then
        game=$(detect_game)
        [ -n "$game" ] && want=2
    fi
    if [ "$want" = "2" ] && [ "$plugged" = "1" ] && [ "$TH_GAME_WHILE_CHARGING" = "0" ]; then
        want=0; game=""
    fi
    if [ "$want" = "0" ] && [ "$TH_CHARGE_BOOST" = "1" ] && [ "$plugged" = "1" ]; then
        want=1
    fi

    cam_now=0
    if [ "$TH_HORAE_ENABLE" = "1" ] && [ "$want" -gt 0 ] && camera_active; then
        cam_now=1
        want=0; game=""
    fi
    raw_want=$want

    if [ "$raw_want" = "2" ]; then
        LIM_B=$TH_BATT_LIMIT_GAME; LIM_S=$TH_SOC_LIMIT_GAME
    else
        LIM_B=$TH_BATT_LIMIT_CHARGE; LIM_S=$TH_SOC_LIMIT_CHARGE
    fi

    now=$(date +%s)
    if [ "$raw_want" -eq 0 ]; then
        [ "$PROTECT" -ne 0 ] && th_log "离开受保护模式，过温保护状态已清除"
        PROTECT=0; OVER_HITS=0; UNDER_HITS=0
    elif [ -z "$bt" ]; then
        UNDER_HITS=0
        OVER_HITS=$((OVER_HITS + 1))
        if [ "$PROTECT" -lt 2 ] && [ "$OVER_HITS" -ge "$TH_PROTECT_HITS" ]; then
            PROTECT=2; PROTECT_SINCE=$now
            th_log "电池温度读取失败，安全起见回退系统默认温控"
        fi
    else
        over=0
        [ "$bt" -ge $((LIM_B * 10)) ] && over=1
        [ "$st" -ge $((LIM_S * 1000)) ] && over=1
        if [ "$over" -eq 1 ]; then
            UNDER_HITS=0
            OVER_HITS=$((OVER_HITS + 1))
            if [ "$PROTECT" -eq 0 ] && [ "$OVER_HITS" -ge "$TH_PROTECT_HITS" ]; then
                PROTECT_SINCE=$now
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
                PROTECT=2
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
                        PROTECT=0; UNDER_HITS=0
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
    [ "$PROTECT" -eq 1 ] && note="(过温轻降档)"
    [ "$PROTECT" -eq 2 ] && note="(过温保护)"
    apply_level "$lvl" "$note"

    # 处于工作档位时持续重申，防息屏/亮屏瞬间系统重置 shell-temp 或重启温控服务
    case "$lvl" in
        1|2|3)
            set_shell_temp "$FAKE_TEMP" >/dev/null 2>&1
            stop_thermal_svcs
            [ "$lvl" = "2" ] && set_cpufreq 1
            ;;
    esac

    if [ "$TH_HORAE_ENABLE" = "1" ]; then
        enforce_horae_off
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
        fi
    fi

    ST_BATT="${bt:-0}"; ST_SOC="${st:-0}"
    write_state

    if [ "$raw_want" -gt 0 ] || [ "$PROTECT" -ne 0 ] || [ "$cam_now" = "1" ]; then
        nap 2
    else
        nap 5
    fi
done
