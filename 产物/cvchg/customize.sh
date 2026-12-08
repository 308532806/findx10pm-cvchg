#!/system/bin/sh
SKIPUNZIP=0
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"

_ver=$(awk -F= '$1=="version"{print $2; exit}' "$MODPATH/module.prop" 2>/dev/null | tr -d '\r ')
[ -n "$_ver" ] || _ver="cvchg"
_model=$(getprop ro.product.model 2>/dev/null)
_plat=$(getprop ro.board.platform 2>/dev/null)
_cos=$(getprop ro.build.version.oplusrom 2>/dev/null)

ui_print "- 恒压充电模块 ${_ver} (OPPO Find X10 Pro Max / PMX110 适配版)"
ui_print "- 当前设备: ${_model:-unknown} | 平台: ${_plat:-unknown} | ColorOS: ${_cos:-unknown}"
ui_print "- 支持 1S 单电芯 UFCS / PPS 恒压快充、闭环温控、协议开关与曲线记录"

if [ -d /proc/oplus-votable ]; then
    ui_print "- 环境自检: /proc/oplus-votable 可用"
else
    ui_print "! 警告: 未检测到 /proc/oplus-votable，请确认本机使用 oplus_chg 驱动"
fi

if [ -f /sys/devices/virtual/oplus_chg/battery/battery_log_head ] || [ -f /sys/class/oplus_chg/battery/battery_log_head ]; then
    ui_print "- 环境自检: oplus_chg battery_log 节点可用"
else
    ui_print "! 警告: 未检测到 battery_log 节点，启动后请查看 logs/cvchg.log"
fi

if [ ! -f "$MODPATH/bin/cvchg.ko" ]; then
    ui_print "- 运行模式: 纯用户态控充模式（未内置 SM8750 cvchg.ko，避免 MT6995 加载失败）"
    ui_print "- 如需启用可选内核钩子，可按 MT6995 内核编译 cvchg.ko 放入 bin/ 目录"
fi

if [ -d /data/adb/Thermal_ColorOs ]; then
    ui_print "- 检测到 ColorOS 温控模块：已默认关闭 SHELL_TEMP_INJECT 避免 emul_temp 冲突"
fi

_modpath_norm=${MODPATH%/}
if [ -n "$_modpath_norm" ] && [ "$_modpath_norm" != "/data/adb/modules/cvchg" ]; then
    if [ -f /data/adb/modules/cvchg/cvchg.conf ]; then
        ui_print "- 保留已有配置: cvchg.conf"
        cp -af /data/adb/modules/cvchg/cvchg.conf "$MODPATH/cvchg.conf"
    fi
    if [ -d /data/adb/modules/cvchg/logs ]; then
        ui_print "- 保留历史日志与充电记录: logs/"
        mkdir -p "$MODPATH/logs"
        cp -af /data/adb/modules/cvchg/logs/. "$MODPATH/logs/" 2>/dev/null
        rm -rf "$MODPATH/logs/.cvchg.lock" \
               "$MODPATH/logs/.service.lock" \
               "$MODPATH/logs/.conf.lock" \
               "$MODPATH/logs"/.*.lock.stale.* 2>/dev/null
        rm -f "$MODPATH/logs/.ht_hold" \
              "$MODPATH/logs/.thermal" \
              "$MODPATH/logs/.state" \
              "$MODPATH/logs/.shell_inject" \
              "$MODPATH/logs/.thermal.tmp."* \
              "$MODPATH/logs/.state.tmp."* 2>/dev/null
    fi
fi

set_perm_recursive "$MODPATH/bin" 0 0 0755 0755
[ -f "$MODPATH/bin/cvchg.ko" ] && set_perm "$MODPATH/bin/cvchg.ko" 0 0 0644
[ -d "$MODPATH/lib" ] && set_perm_recursive "$MODPATH/lib" 0 0 0755 0644
[ -d "$MODPATH/webroot" ] && set_perm_recursive "$MODPATH/webroot" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
[ -f "$MODPATH/action.sh" ] && set_perm "$MODPATH/action.sh" 0 0 0755
[ -f "$MODPATH/uninstall.sh" ] && set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/cvchg.conf" 0 0 0644
