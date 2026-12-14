#!/system/bin/sh
# ============================================================================
# thermal_common.sh — 集成温控、游戏解放与厂商热表管理公共库
# 专为 OPPO Find X10 Pro Max (PMX110 / MT6995 / ColorOS 17) 设计
# 零冲突原则：绝不触碰 /proc/oplus-votable/* 与 thermal_zone*/emul_temp
# ============================================================================

TH_CONF_VER_DEF=2

TH_DEF_ENABLE=1
TH_DEF_GAME_BOOST=1
TH_DEF_CHARGE_BOOST=1
TH_DEF_GAME_WHILE_CHARGING=0
TH_DEF_HORAE_ENABLE=1
TH_DEF_PROTECT_SOFT_FIRST=1
TH_DEF_SOC_FILTER=1
TH_DEF_DIAG_TRACE=0
TH_DEF_BATT_LIMIT_GAME=50
TH_DEF_BATT_LIMIT_CHARGE=48
TH_DEF_BATT_HYST=4
TH_DEF_SOC_LIMIT_GAME=100
TH_DEF_SOC_LIMIT_CHARGE=100
TH_DEF_SOC_HYST=8
TH_DEF_PROTECT_HITS=3
TH_DEF_RELEASE_HITS=6
TH_DEF_PROTECT_HOLD=45
TH_DEF_SOC_MIN_VALID=10
TH_DEF_LOG_MAX_LINES=150

# 保留 vendor.thermal-mediatek (MTK 温控 HAL，v4.0.7 实测停掉可能导致充电栈失温退回保守档)
TH_THERMAL_SVCS="thermal-engine thermal-engine-v2 vendor.thermal-engine thermal_core"
TH_HORAE_PROP="persist.sys.horae.enable"
TH_HORAE_SVC="horae"

_TH_SRC=""

_th_raw() {
    [ -r "$_TH_SRC" ] || return 0
    sed -n "s/^$1=//p" "$_TH_SRC" 2>/dev/null | tail -n 1 | tr -d ' \t\r'
}

_th_num() {
    local v d=$2 lo=$3 hi=$4
    v=$(_th_raw "$1")
    case "$v" in ''|*[!0-9]*) v=$d ;; esac
    [ "$v" -lt "$lo" ] && v=$lo
    [ "$v" -gt "$hi" ] && v=$hi
    printf '%s' "$v"
}

_th_bool() {
    local v
    v=$(_th_raw "$1")
    case "$v" in
        0|1) printf '%s' "$v" ;;
        *)   printf '%s' "${2:-1}" ;;
    esac
}

th_conf_defaults() {
    TH_CONF_VER=$TH_CONF_VER_DEF
    TH_ENABLE=$TH_DEF_ENABLE
    TH_GAME_BOOST=$TH_DEF_GAME_BOOST
    TH_CHARGE_BOOST=$TH_DEF_CHARGE_BOOST
    TH_GAME_WHILE_CHARGING=$TH_DEF_GAME_WHILE_CHARGING
    TH_HORAE_ENABLE=$TH_DEF_HORAE_ENABLE
    TH_PROTECT_SOFT_FIRST=$TH_DEF_PROTECT_SOFT_FIRST
    TH_SOC_FILTER=$TH_DEF_SOC_FILTER
    TH_DIAG_TRACE=$TH_DEF_DIAG_TRACE
    TH_BATT_LIMIT_GAME=$TH_DEF_BATT_LIMIT_GAME
    TH_BATT_LIMIT_CHARGE=$TH_DEF_BATT_LIMIT_CHARGE
    TH_BATT_HYST=$TH_DEF_BATT_HYST
    TH_SOC_LIMIT_GAME=$TH_DEF_SOC_LIMIT_GAME
    TH_SOC_LIMIT_CHARGE=$TH_DEF_SOC_LIMIT_CHARGE
    TH_SOC_HYST=$TH_DEF_SOC_HYST
    TH_PROTECT_HITS=$TH_DEF_PROTECT_HITS
    TH_RELEASE_HITS=$TH_DEF_RELEASE_HITS
    TH_PROTECT_HOLD=$TH_DEF_PROTECT_HOLD
    TH_SOC_MIN_VALID=$TH_DEF_SOC_MIN_VALID
    TH_LOG_MAX_LINES=$TH_DEF_LOG_MAX_LINES
    TH_SOC_IGNORE=""
}

th_conf_read() {
    local _orig_ver=""
    TH_CONF_MIGRATED=0
    _TH_SRC="$1"
    if [ ! -r "$_TH_SRC" ]; then
        th_conf_defaults
        return 0
    fi
    _orig_ver=$(_th_raw TH_CONF_VER)
    case "$_orig_ver" in ''|*[!0-9]*) _orig_ver=1 ;; esac
    TH_CONF_VER=$TH_CONF_VER_DEF
    TH_ENABLE=$(_th_bool TH_ENABLE "$TH_DEF_ENABLE")
    TH_GAME_BOOST=$(_th_bool TH_GAME_BOOST "$TH_DEF_GAME_BOOST")
    TH_CHARGE_BOOST=$(_th_bool TH_CHARGE_BOOST "$TH_DEF_CHARGE_BOOST")
    TH_GAME_WHILE_CHARGING=$(_th_bool TH_GAME_WHILE_CHARGING "$TH_DEF_GAME_WHILE_CHARGING")
    TH_HORAE_ENABLE=$(_th_bool TH_HORAE_ENABLE "$TH_DEF_HORAE_ENABLE")
    TH_PROTECT_SOFT_FIRST=$(_th_bool TH_PROTECT_SOFT_FIRST "$TH_DEF_PROTECT_SOFT_FIRST")
    TH_SOC_FILTER=$(_th_bool TH_SOC_FILTER "$TH_DEF_SOC_FILTER")
    TH_DIAG_TRACE=$(_th_bool TH_DIAG_TRACE "$TH_DEF_DIAG_TRACE")
    TH_BATT_LIMIT_GAME=$(_th_num TH_BATT_LIMIT_GAME "$TH_DEF_BATT_LIMIT_GAME" 35 55)
    TH_BATT_LIMIT_CHARGE=$(_th_num TH_BATT_LIMIT_CHARGE "$TH_DEF_BATT_LIMIT_CHARGE" 35 55)
    TH_BATT_HYST=$(_th_num TH_BATT_HYST "$TH_DEF_BATT_HYST" 1 20)
    TH_SOC_LIMIT_GAME=$(_th_num TH_SOC_LIMIT_GAME "$TH_DEF_SOC_LIMIT_GAME" 70 105)
    TH_SOC_LIMIT_CHARGE=$(_th_num TH_SOC_LIMIT_CHARGE "$TH_DEF_SOC_LIMIT_CHARGE" 70 105)
    TH_SOC_HYST=$(_th_num TH_SOC_HYST "$TH_DEF_SOC_HYST" 1 30)
    TH_PROTECT_HITS=$(_th_num TH_PROTECT_HITS "$TH_DEF_PROTECT_HITS" 1 20)
    TH_RELEASE_HITS=$(_th_num TH_RELEASE_HITS "$TH_DEF_RELEASE_HITS" 1 40)
    TH_PROTECT_HOLD=$(_th_num TH_PROTECT_HOLD "$TH_DEF_PROTECT_HOLD" 0 600)
    TH_SOC_MIN_VALID=$(_th_num TH_SOC_MIN_VALID "$TH_DEF_SOC_MIN_VALID" 5 60)
    TH_LOG_MAX_LINES=$(_th_num TH_LOG_MAX_LINES "$TH_DEF_LOG_MAX_LINES" 20 1000)
    TH_SOC_IGNORE=$(_th_raw TH_SOC_IGNORE | sed -e 's/[^A-Za-z0-9_,-]//g')
    # 配置版本迁移 (v1 -> v2)：旧默认充电 SoC 阈值 92℃ 易被 MT6995 瞬时毛刺误触导致快充掉压，平滑迁至 100℃
    if [ "$_orig_ver" -lt 2 ] && [ "$TH_SOC_LIMIT_CHARGE" = "92" ]; then
        TH_SOC_LIMIT_CHARGE=$TH_DEF_SOC_LIMIT_CHARGE
        TH_CONF_MIGRATED=1
    fi
}

th_conf_emit() {
    cat <<EOF
# ============================================================================
# thermal.conf — 集成温控与游戏性能解放配置 (Find X10 Pro Max / PMX110)
# 修改后 thermald.sh 2~5 秒内自动热重载，无需重启手机
# ============================================================================
TH_CONF_VER=$TH_CONF_VER_DEF

# ---- 功能开关 (1=开 0=关) ----
TH_ENABLE=$TH_ENABLE
TH_GAME_BOOST=$TH_GAME_BOOST
TH_CHARGE_BOOST=$TH_CHARGE_BOOST
TH_GAME_WHILE_CHARGING=$TH_GAME_WHILE_CHARGING
TH_HORAE_ENABLE=$TH_HORAE_ENABLE
TH_PROTECT_SOFT_FIRST=$TH_PROTECT_SOFT_FIRST
TH_SOC_FILTER=$TH_SOC_FILTER
TH_DIAG_TRACE=$TH_DIAG_TRACE

# ---- 过温保护阈值 (°C) ----
# 充电保护默认 48°C：高于 cvchg 默认目标温 45°C 留足 PI 调节余量，低于 50°C 硬退回线
TH_BATT_LIMIT_GAME=$TH_BATT_LIMIT_GAME
TH_BATT_LIMIT_CHARGE=$TH_BATT_LIMIT_CHARGE
TH_BATT_HYST=$TH_BATT_HYST
TH_SOC_LIMIT_GAME=$TH_SOC_LIMIT_GAME
TH_SOC_LIMIT_CHARGE=$TH_SOC_LIMIT_CHARGE
TH_SOC_HYST=$TH_SOC_HYST

# ---- 防误触发与过滤 ----
TH_PROTECT_HITS=$TH_PROTECT_HITS
TH_RELEASE_HITS=$TH_RELEASE_HITS
TH_PROTECT_HOLD=$TH_PROTECT_HOLD
TH_SOC_MIN_VALID=$TH_SOC_MIN_VALID
TH_LOG_MAX_LINES=$TH_LOG_MAX_LINES
TH_SOC_IGNORE=$TH_SOC_IGNORE
EOF
}

th_conf_write_atomic() {
    local dst=$1 tmp="${1}.tmp.$$" bak="${1}.bak"
    th_conf_emit > "$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
    chmod 0644 "$tmp" 2>/dev/null
    [ -s "$dst" ] && cp -f "$dst" "$bak" 2>/dev/null || true
    mv -f "$tmp" "$dst" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
    sync 2>/dev/null || true
    return 0
}

th_conf_is_valid() {
    [ -s "$1" ] || return 1
    grep -q '^TH_BATT_LIMIT_GAME=' "$1" 2>/dev/null || return 1
    grep -q '^TH_SOC_LIMIT_GAME=' "$1" 2>/dev/null || return 1
    return 0
}

# 过滤硬件门限/非温度温区节点（防止 95℃ cpu-hw-trip-* 假高温误触发）
th_zone_is_temp() {
    case "$1" in
        ''|*trip*|*limit*|*thresh*|*setpoint*|*critical*|*target*|*cooling*|*step*|*max*|*min*|*emergency*) return 1 ;;
    esac
    case "$1" in
        cpu*|gpu*) return 0 ;;
    esac
    return 1
}

# 精确挂载本模块 patch 的厂商配置文件，并记录到 logs/.vendor_mounts 供卸载零残留清理
th_ensure_vendor_mounts() {
    local md=${1:-$MODDIR} mf rec _folder _src _dst _s_id _d_id _mounted=0 _oifs
    mf="$md/logs/.vendor_mounts"
    mkdir -p "$md/logs" 2>/dev/null
    rec="$mf.tmp.$$"
    : > "$rec" 2>/dev/null

    for _folder in my_product my_heytap my_stock odm vendor; do
        [ -d "$md/$_folder" ] && [ ! -L "$md/$_folder" ] || continue
        _oifs=$IFS
        IFS='
'
        for _src in $(find "$md/$_folder" -type f 2>/dev/null); do
            IFS=$_oifs
            _dst="${_src#$md}"
            [ -f "$_dst" ] || continue
            _s_id=$(stat -c '%d:%i' "$_src" 2>/dev/null)
            _d_id=$(stat -c '%d:%i' "$_dst" 2>/dev/null)
            if [ -z "$_s_id" ] || [ "$_s_id" != "$_d_id" ]; then
                if ! cmp -s "$_src" "$_dst" 2>/dev/null; then
                    chcon --reference="$_dst" "$_src" 2>/dev/null || true
                    chmod 0644 "$_src" 2>/dev/null
                    mount --bind "$_src" "$_dst" 2>/dev/null
                fi
            fi
            _s_id=$(stat -c '%d:%i' "$_src" 2>/dev/null)
            _d_id=$(stat -c '%d:%i' "$_dst" 2>/dev/null)
            if { [ -n "$_s_id" ] && [ "$_s_id" = "$_d_id" ]; } || cmp -s "$_src" "$_dst" 2>/dev/null; then
                _mounted=$((_mounted + 1))
                printf '%s\n' "$_dst" >> "$rec" 2>/dev/null
            fi
        done
        IFS=$_oifs
    done
    mv -f "$rec" "$mf" 2>/dev/null || rm -f "$rec" 2>/dev/null
    TH_VENDOR_MOUNTED=$_mounted
    return 0
}

# 仅卸载本模块挂载的厂商配置文件，绝不误伤分区或其他模块
th_unmount_vendor_mounts() {
    local md=${1:-$MODDIR} mf _mp _dev _rest
    mf="$md/logs/.vendor_mounts"
    if [ -r "$mf" ]; then
        while IFS= read -r _mp || [ -n "$_mp" ]; do
            [ -n "$_mp" ] || continue
            [ -f "$_mp" ] || continue
            while umount -l "$_mp" 2>/dev/null; do :; done
        done < "$mf"
        rm -f "$mf" 2>/dev/null
    fi
    # 兜底：若 .vendor_mounts 丢失，按本模块目录内实际存在的补丁目标精确卸载
    for _folder in my_product my_heytap my_stock odm vendor; do
        [ -d "$md/$_folder" ] && [ ! -L "$md/$_folder" ] || continue
        find "$md/$_folder" -type f 2>/dev/null | while IFS= read -r _src; do
            _mp="${_src#$md}"
            [ -f "$_mp" ] || continue
            if grep -qF " $_mp " /proc/mounts 2>/dev/null; then
                while umount -l "$_mp" 2>/dev/null; do :; done
            fi
        done
    done
    return 0
}

# 完整还原温控节点、温控服务与持久化属性（绝不碰 oplus-votable 与 emul_temp）
th_restore_system_state() {
    local md=${1:-$MODDIR} full_restore=${2:-1} i s _orig_sla=""
    for i in 0 1 2 3 4 5 6 7 8 9; do
        [ -e /proc/shell-temp ] && echo "$i 0" > /proc/shell-temp 2>/dev/null
    done
    [ -e /proc/game_opt/disable_cpufreq_limit ] && echo 0 > /proc/game_opt/disable_cpufreq_limit 2>/dev/null

    if [ -f "$md/logs/.thermald_stopped_svcs" ]; then
        while IFS= read -r s || [ -n "$s" ]; do
            [ -n "$s" ] && setprop ctl.start "$s" 2>/dev/null
        done < "$md/logs/.thermald_stopped_svcs"
        rm -f "$md/logs/.thermald_stopped_svcs" 2>/dev/null
    fi
    for s in $TH_THERMAL_SVCS; do
        [ "$(getprop "init.svc.$s" 2>/dev/null)" = "stopped" ] && setprop ctl.start "$s" 2>/dev/null
    done

    if [ "$full_restore" = "1" ]; then
        if [ -f "$md/logs/.orig_wifi_sla" ]; then
            _orig_sla=$(tr -d ' \t\r\n' < "$md/logs/.orig_wifi_sla" 2>/dev/null)
        fi
        if [ -n "$_orig_sla" ]; then
            resetprop -p persist.sys.oplus.wifi.sla.game_high_temperature "$_orig_sla" 2>/dev/null || true
            setprop persist.sys.oplus.wifi.sla.game_high_temperature "$_orig_sla" 2>/dev/null || true
        else
            resetprop -p --delete persist.sys.oplus.wifi.sla.game_high_temperature 2>/dev/null || true
        fi
        resetprop -p "$TH_HORAE_PROP" 1 2>/dev/null || resetprop "$TH_HORAE_PROP" 1 2>/dev/null || true
        setprop "$TH_HORAE_PROP" 1 2>/dev/null || true
        setprop ctl.start "$TH_HORAE_SVC" 2>/dev/null || true
    fi
    return 0
}

# 优先通过 busybox sh 启动 thermald.sh（RSS ~700KB vs /system/bin/sh ~3.7MB），无 busybox 时安全回退
th_spawn_thermald() {
    local md=${1:-$MODDIR} _bb="" _use_bb=""
    [ -f "$md/bin/thermald.sh" ] || return 1
    for _bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
        if [ -x "$_bb" ]; then
            _use_bb="$_bb"
            break
        fi
    done
    if [ -z "$_use_bb" ] && command -v busybox >/dev/null 2>&1; then
        _use_bb=$(command -v busybox)
    fi
    if [ -n "$_use_bb" ]; then
        if command -v setsid >/dev/null 2>&1; then
            ( setsid "$_use_bb" sh "$md/bin/thermald.sh" >/dev/null 2>&1 </dev/null & ) 2>/dev/null
        else
            ( "$_use_bb" sh "$md/bin/thermald.sh" >/dev/null 2>&1 </dev/null & ) 2>/dev/null
        fi
    else
        if command -v setsid >/dev/null 2>&1; then
            ( setsid sh "$md/bin/thermald.sh" >/dev/null 2>&1 </dev/null & ) 2>/dev/null
        else
            ( sh "$md/bin/thermald.sh" >/dev/null 2>&1 </dev/null & ) 2>/dev/null
        fi
    fi
}
