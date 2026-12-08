#!/system/bin/sh
SKIPUNZIP=0
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"

_ver=$(awk -F= '$1=="version"{print $2; exit}' "$MODPATH/module.prop" 2>/dev/null | tr -d '\r ')
[ -n "$_ver" ] || _ver="cvchg"
_model=$(getprop ro.product.model 2>/dev/null)
_plat=$(getprop ro.board.platform 2>/dev/null)
_cos=$(getprop ro.build.version.oplusrom 2>/dev/null)

ui_print "- 恒压充电与温控整合版 ${_ver} (OPPO Find X10 Pro Max / PMX110)"
ui_print "- 当前设备: ${_model:-unknown} | 平台: ${_plat:-unknown} | ColorOS: ${_cos:-unknown}"
ui_print "- 集成能力: 1S 单电芯 UFCS/PPS 恒压快充 + 厂商热表松绑 + Horae 接管 + 游戏温控解放"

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
    ui_print "- 控充模式: 纯用户态模式（适配 MT6995，零内核加载报错）"
fi

if [ -d /data/adb/modules/ColorOs ] && [ ! -f /data/adb/modules/ColorOs/disable ]; then
    ui_print "! 提示: 检测到独立版 ColorOS_Thermal 模块已启用，本整合版已内置全部温控与热表优化"
    ui_print "! 建议重启前禁用或卸载独立版 ColorOS_Thermal，避免重复控制 horae"
fi

mkdir -p "$MODPATH/logs" 2>/dev/null

# 记录原厂 wifi sla 属性值，供卸载时完整还原
_cur_sla=$(getprop persist.sys.oplus.wifi.sla.game_high_temperature 2>/dev/null | tr -d ' \t\r\n')
if [ -f /data/adb/modules/cvchg/logs/.orig_wifi_sla ]; then
    cp -af /data/adb/modules/cvchg/logs/.orig_wifi_sla "$MODPATH/logs/.orig_wifi_sla" 2>/dev/null
elif [ -n "$_cur_sla" ] && [ "$_cur_sla" != "52" ]; then
    printf '%s\n' "$_cur_sla" > "$MODPATH/logs/.orig_wifi_sla" 2>/dev/null
fi

_modpath_norm=${MODPATH%/}
if [ -n "$_modpath_norm" ] && [ "$_modpath_norm" != "/data/adb/modules/cvchg" ]; then
    for _cf in cvchg.conf thermal.conf camera_list.conf; do
        if [ -f "/data/adb/modules/cvchg/$_cf" ]; then
            ui_print "- 保留已有配置: $_cf"
            cp -af "/data/adb/modules/cvchg/$_cf" "$MODPATH/$_cf"
        fi
    done
    if [ -f /data/adb/modules/cvchg/games.conf ]; then
        _old_gn=$(grep -vE '^[[:space:]]*(#|$)' /data/adb/modules/cvchg/games.conf 2>/dev/null | wc -l | tr -d ' ')
        if [ "${_old_gn:-0}" -gt 0 ]; then
            ui_print "- 保留已有游戏名单: games.conf (${_old_gn} 款)"
            cp -af /data/adb/modules/cvchg/games.conf "$MODPATH/games.conf"
        else
            ui_print "- 启用新版默认游戏名单: QQ飞车 / 王者荣耀"
        fi
    fi
    if [ -d /data/adb/modules/cvchg/logs ]; then
        ui_print "- 保留历史日志与充电记录: logs/"
        cp -af /data/adb/modules/cvchg/logs/. "$MODPATH/logs/" 2>/dev/null
        rm -rf "$MODPATH/logs/.cvchg.lock" \
               "$MODPATH/logs/.service.lock" \
               "$MODPATH/logs/.conf.lock" \
               "$MODPATH/logs/.thermald.lock" \
               "$MODPATH/logs"/.*.lock.stale.* 2>/dev/null
        rm -f "$MODPATH/logs/.ht_hold" \
              "$MODPATH/logs/.thermal" \
              "$MODPATH/logs/.state" \
              "$MODPATH/logs/.thermald_state" \
              "$MODPATH/logs/.shell_inject" \
              "$MODPATH/logs/.thermal.tmp."* \
              "$MODPATH/logs/.state.tmp."* \
              "$MODPATH/logs/.thermald_state.tmp."* 2>/dev/null
    fi
fi

# 首次安装时，若本机曾有独立版 ColorOS_Thermal 的游戏名单且当前 games.conf 尚无包名，自动导入
if [ -f /data/adb/Thermal_ColorOs/game ]; then
    _has_games=$(grep -vE '^[[:space:]]*(#|$)' "$MODPATH/games.conf" 2>/dev/null | wc -l | tr -d ' ')
    if [ "${_has_games:-0}" -eq 0 ]; then
        _imp=$(tr -d '\r' < /data/adb/Thermal_ColorOs/game 2>/dev/null | sed -e 's/#.*//' -e 's/[[:space:]]//g' | grep -E '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$' | sort -u)
        if [ -n "$_imp" ]; then
            printf '%s\n' "$_imp" >> "$MODPATH/games.conf"
            ui_print "- 已自动迁移原有游戏名单至 games.conf"
        fi
    fi
fi

# 安装期安全改写厂商充电热表与高温门限配置（原厂备份保存在 $MODPATH/vendor_pristine）
if [ -f "$MODPATH/bin/patch_vendor.sh" ]; then
    ui_print "- 正在改写厂商充电热表与高温保护配置..."
    MODPATH="$MODPATH" sh "$MODPATH/bin/patch_vendor.sh"
fi

set_perm_recursive "$MODPATH/bin" 0 0 0755 0755
[ -f "$MODPATH/bin/cvchg.ko" ] && set_perm "$MODPATH/bin/cvchg.ko" 0 0 0644
[ -d "$MODPATH/lib" ] && set_perm_recursive "$MODPATH/lib" 0 0 0755 0644
[ -d "$MODPATH/webroot" ] && set_perm_recursive "$MODPATH/webroot" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
[ -f "$MODPATH/action.sh" ] && set_perm "$MODPATH/action.sh" 0 0 0755
[ -f "$MODPATH/uninstall.sh" ] && set_perm "$MODPATH/uninstall.sh" 0 0 0755
for _cf in cvchg.conf thermal.conf games.conf camera_list.conf system.prop; do
    [ -f "$MODPATH/$_cf" ] && set_perm "$MODPATH/$_cf" 0 0 0644
done
