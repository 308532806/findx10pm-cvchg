#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"
# ============================================================================
# uninstall.sh — 零残留完整卸载清理
#   1) 终止全部进程 (service.sh / cvchg.sh / charger_wait / thermald.sh)
#   2) 清除全部内核钩子、shell_back/emul_temp、oplus-votable 强控、恢复 MMI
#   3) 还原 /proc/shell-temp、game_opt、系统温控服务、Horae 与 wifi_sla 持久属性
#   4) 精确卸载本模块 bind mount 的厂商配置文件（不误伤分区或其他模块）
#   5) 清理运行态文件（所有配置与备份均位于 $MODDIR 内，随模块移除零外部残留）
# ============================================================================
case "$0" in
    */*) _udir=${0%/*} ;;
    *)   _udir=. ;;
esac
MODDIR=$(cd "$_udir" 2>/dev/null && pwd)
[ -n "$MODDIR" ] || MODDIR=/data/adb/modules/cvchg

un_clear_hooks() {
    if command -v clear_kernel_hooks >/dev/null 2>&1; then
        clear_kernel_hooks
    else
        local p
        for p in /sys/module/cvchg/parameters/full_hook /sys/module/cvchg/parameters/ladder_hook /sys/module/cvchg/parameters/warm_hook /sys/module/cvchg/parameters/pdo_hook; do
            [ -w "$p" ] && echo 0 > "$p" 2>/dev/null
        done
    fi
    if command -v shell_temp_inject_clear >/dev/null 2>&1; then
        shell_temp_inject_clear
    else
        local tz t
        for tz in /sys/class/thermal/thermal_zone*; do
            [ -d "$tz" ] || continue
            t=$(cat "$tz/type" 2>/dev/null)
            [ "$t" = "shell_back" ] && [ -e "$tz/emul_temp" ] && printf '0\n' > "$tz/emul_temp" 2>/dev/null
        done
    fi
}

un_rmmod_cvchg() {
    grep -q '^cvchg ' /proc/modules 2>/dev/null || return 0
    if ! rmmod cvchg 2>/dev/null; then
        sleep 1
        rmmod cvchg 2>/dev/null || return 1
    fi
    return 0
}

if [ -f "$MODDIR/lib/common.sh" ]; then
    . "$MODDIR/lib/common.sh"
    kill_module_procs all "$MODDIR"
    un_clear_hooks
    un_rmmod_cvchg || true
    clear_all_forces
    command -v plc_force_buck_clear >/dev/null 2>&1 && plc_force_buck_clear
    ht_hold_clear
else
    pids=$( { ps -A -o pid,cmdline 2>/dev/null || ps -A -o pid,args 2>/dev/null; } | awk -v md="$MODDIR" '
        index($0, md "/service.sh") ||
        index($0, md "/bin/charger_wait") || $2 == "charger_wait" ||
        index($0, md "/bin/cvchg.sh") ||
        index($0, md "/bin/thermald.sh") { print $1 }
    ')
    if [ -n "$pids" ]; then
        kill $pids 2>/dev/null
        sleep 1
        kill -9 $pids 2>/dev/null
    fi
    un_clear_hooks
    un_rmmod_cvchg || true
    VOT_NODES="UFCS_CURR PPS_CURR COOL_DOWN FV_MAX GAUGE_UPDATE UFCS_DISABLE VOOC_DISABLE PPS_DISABLE CHG_DISABLE"
    STOCK_HANDOVER_NODES="VOOC_CURR WIRED_FCC WIRED_ICL PLC_FORCE_BUCK"
    for v in $VOT_NODES $STOCK_HANDOVER_NODES; do
        if [ -e "/proc/oplus-votable/$v/force_val" ] || [ -e "/proc/oplus-votable/$v/force_active" ]; then
            chmod 0644 /proc/oplus-votable/$v/force_active /proc/oplus-votable/$v/force_val 2>/dev/null
            echo 0 > /proc/oplus-votable/$v/force_active 2>/dev/null
            echo 0 > /proc/oplus-votable/$v/force_val 2>/dev/null
            chmod 0444 /proc/oplus-votable/$v/force_active /proc/oplus-votable/$v/force_val 2>/dev/null
        fi
    done
    for MMI in /sys/devices/virtual/oplus_chg/battery/mmi_charging_enable /sys/class/oplus_chg/battery/mmi_charging_enable; do
        if [ -e "$MMI" ]; then
            chmod 0644 "$MMI" 2>/dev/null
            echo 1 > "$MMI" 2>/dev/null
            break
        fi
    done
    rm -f "$MODDIR/logs/.ht_hold" 2>/dev/null
fi

# 还原温控节点、服务、持久属性并精确卸载厂商配置 bind mount
if [ -f "$MODDIR/lib/thermal_common.sh" ]; then
    . "$MODDIR/lib/thermal_common.sh"
    th_restore_system_state "$MODDIR" 1
    th_unmount_vendor_mounts "$MODDIR"
else
    for i in 0 1 2 3 4 5 6 7 8 9; do echo "$i 0" > /proc/shell-temp 2>/dev/null; done
    [ -e /proc/game_opt/disable_cpufreq_limit ] && echo 0 > /proc/game_opt/disable_cpufreq_limit 2>/dev/null
    for s in thermal-engine thermal-engine-v2 vendor.thermal-engine thermal_core vendor.thermal-mediatek; do
        [ "$(getprop "init.svc.$s" 2>/dev/null)" = "stopped" ] && setprop ctl.start "$s" 2>/dev/null
    done
    resetprop -p persist.sys.horae.enable 1 2>/dev/null || resetprop persist.sys.horae.enable 1 2>/dev/null || true
    setprop persist.sys.horae.enable 1 2>/dev/null || true
    setprop ctl.start horae 2>/dev/null || true
fi

rm -rf "$MODDIR/logs/.cvchg.lock" \
       "$MODDIR/logs/.service.lock" \
       "$MODDIR/logs/.conf.lock" \
       "$MODDIR/logs/.thermald.lock" 2>/dev/null || true
rm -f "$MODDIR/logs/.thermal" \
      "$MODDIR/logs/.state" \
      "$MODDIR/logs/.thermald_state" \
      "$MODDIR/logs/.usage_stats" \
      "$MODDIR/logs/diag_trace.log" \
      "$MODDIR/logs/diag_trace.log.tmp.*" \
      "$MODDIR/logs/.usage_stats.tmp."* \
      "$MODDIR/logs/.shell_inject" \
      "$MODDIR/logs/.vendor_mounts" \
      "$MODDIR/logs/.thermald_stopped_svcs" \
      "$MODDIR/logs/.thermal.tmp."* \
      "$MODDIR/logs/.state.tmp."* \
      "$MODDIR/logs/.thermald_state.tmp."* 2>/dev/null || true
sync 2>/dev/null || true
