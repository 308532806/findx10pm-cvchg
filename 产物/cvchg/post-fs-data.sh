#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"
# Boot-early cleanup + Horae early control + vendor thermal table bind-mount
case "$0" in
    */*) _pdir=${0%/*} ;;
    *)   _pdir=. ;;
esac
MODDIR=$(cd "$_pdir" 2>/dev/null && pwd)
[ -n "$MODDIR" ] || MODDIR=/data/adb/modules/cvchg

if [ -f "$MODDIR/lib/common.sh" ]; then
    . "$MODDIR/lib/common.sh"
    command -v kill_module_procs >/dev/null 2>&1 && kill_module_procs all "$MODDIR"
    clear_all_forces
    command -v plc_force_buck_clear >/dev/null 2>&1 && plc_force_buck_clear
    command -v clear_kernel_hooks >/dev/null 2>&1 && clear_kernel_hooks
    command -v shell_temp_inject_clear >/dev/null 2>&1 && shell_temp_inject_clear
    ht_hold_clear
else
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
    for p in /sys/module/cvchg/parameters/full_hook /sys/module/cvchg/parameters/ladder_hook /sys/module/cvchg/parameters/warm_hook /sys/module/cvchg/parameters/pdo_hook; do
        [ -e "$p" ] && echo 0 > "$p" 2>/dev/null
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

rm -rf "$MODDIR/logs/.cvchg.lock" \
       "$MODDIR/logs/.service.lock" \
       "$MODDIR/logs/.conf.lock" \
       "$MODDIR/logs/.thermald.lock" \
       "$MODDIR/logs"/.*.lock.stale.* 2>/dev/null
rm -f "$MODDIR/logs/.thermal" \
      "$MODDIR/logs/.state" \
      "$MODDIR/logs/.thermald_state" \
      "$MODDIR/logs/.shell_inject" \
      "$MODDIR/logs/.thermal.tmp."* \
      "$MODDIR/logs/.state.tmp."* \
      "$MODDIR/logs/.thermald_state.tmp."* 2>/dev/null

# 集成温控早期接管：在 system_server 启动前按配置压制 Horae 并挂载厂商充电热表
if [ -f "$MODDIR/lib/thermal_common.sh" ]; then
    . "$MODDIR/lib/thermal_common.sh"
    th_conf_read "$MODDIR/thermal.conf"
    if [ "$TH_ENABLE" = "1" ] && [ "$TH_HORAE_ENABLE" = "1" ]; then
        resetprop "$TH_HORAE_PROP" 0 2>/dev/null || true
        setprop "$TH_HORAE_PROP" 0 2>/dev/null || true
        setprop ctl.stop "$TH_HORAE_SVC" 2>/dev/null || true
    else
        resetprop "$TH_HORAE_PROP" 1 2>/dev/null || true
        setprop "$TH_HORAE_PROP" 1 2>/dev/null || true
    fi
    if [ "$TH_ENABLE" = "1" ]; then
        th_ensure_vendor_mounts "$MODDIR"
    fi
fi

exit 0
