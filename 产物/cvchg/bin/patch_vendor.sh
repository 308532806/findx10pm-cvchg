#!/system/bin/sh
# ============================================================================
# patch_vendor.sh — 安装期安全改写厂商充电热表与高温门限配置
#   1) sys_thermal_config.xml（关总开关、抬高阈值）
#   2) sys_high_temp_protect*.xml（关高温禁闪充门限）
#   3) devices_config.json（放宽电池允许温度区间至 10~50℃）
#   4) charging_*.txt（纯 POSIX shell 将 >=33.0℃ 高温段上移 +5.0℃，保留低温启动段与完整列）
# 原厂备份统一存放在 $MODPATH/vendor_pristine/，卸载随模块目录彻底清除，零外部残留。
# ============================================================================
command -v ui_print >/dev/null 2>&1 || ui_print() { echo "$@"; }

if [ -z "$MODPATH" ]; then
    case "$0" in */*) _pvdir=${0%/*} ;; *) _pvdir=. ;; esac
    MODPATH=$(cd "$_pvdir/.." 2>/dev/null && pwd)
fi
[ -n "$MODPATH" ] || exit 0
HOR_PRISTINE="$MODPATH/vendor_pristine"
PATCH_DIRS="/odm /my_product /my_stock /my_heytap /vendor /system/vendor /product /system"

hor_pick() {
    local _src="$1"
    case "$_src" in
        /data/*|"$MODPATH"/*) return 1 ;;
    esac
    [ -f "$_src" ] || return 1
    mkdir -p "$HOR_PRISTINE$(dirname "$_src")" 2>/dev/null
    while umount -l "$_src" 2>/dev/null; do :; done
    if ! grep -qF " $_src " /proc/mounts 2>/dev/null || [ ! -s "$HOR_PRISTINE$_src" ]; then
        cp -af "$_src" "$HOR_PRISTINE$_src" 2>/dev/null || cp -f "$_src" "$HOR_PRISTINE$_src" 2>/dev/null || return 1
    fi
    printf '%s' "$HOR_PRISTINE$_src"
}

hor_copy_context() {
    local _orig_f="$1" _dst_f="$2"
    [ -f "$_dst_f" ] || return 0
    chmod 0644 "$_dst_f" 2>/dev/null
    chown 0:0 "$_dst_f" 2>/dev/null
    if [ -e "$_orig_f" ]; then
        chcon --reference="$_orig_f" "$_dst_f" 2>/dev/null || true
    fi
}

hor_targets() {
    local _d
    for _d in $PATCH_DIRS; do
        [ -d "$_d" ] || continue
        find "$_d" -maxdepth 4 -name "$1" 2>/dev/null
    done | grep -v '^/data/' | sort -u
}

hor_sed_override() {
    local _name="$1" _overrides="$2" _file _orig _o _k _v
    for _file in $(hor_targets "$_name"); do
        _orig=$(hor_pick "$_file") || continue
        mkdir -p "$MODPATH$(dirname "$_file")" 2>/dev/null
        cp -f "$_orig" "$MODPATH$_file.work" 2>/dev/null || continue
        for _o in $_overrides; do
            _k=$(printf '%s' "$_o" | cut -f1 -d '=')
            _v=$(printf '%s' "$_o" | cut -f2- -d '=')
            sed -i "s#<$_k>[^<]*</$_k>#<$_k>$_v</$_k>#g" "$MODPATH$_file.work" 2>/dev/null
            sed -i "s#\([^A-Za-z0-9_.-]\)$_k=\"[^\"]*\"#\1$_k=\"$_v\"#g" "$MODPATH$_file.work" 2>/dev/null
        done
        mv -f "$MODPATH$_file.work" "$MODPATH$_file" 2>/dev/null
        hor_copy_context "$_file" "$MODPATH$_file"
    done
}

# 1) sys_thermal_config.xml
hor_sed_override 'sys_thermal_config.xml' \
"isOpen=0 more_heat_threshold=550 heat_threshold=530 less_heat_threshold=500 preheat_threshold=480 preheat_dex_oat_threshold=460 thermal_battery_temp=0 is_feature_on=0 is_upload_log=0 is_upload_errlog=0"

# 2) sys_high_temp_protect*.xml
hor_sed_override 'sys_high_temp_protect*xml' \
"isOpen=0 HighTemperatureProtectSwitch=false HighTemperatureShutdownSwitch=false HighTemperatureFirstStepSwitch=false HighTemperatureProtectFirstStepIn=550 HighTemperatureProtectFirstStepOut=530 HighTemperatureProtectThresholdIn=570 HighTemperatureProtectThresholdOut=550 HighTemperatureProtectShutDown=750 MediumTemperatureProtectThreshold=10000 HighTemperatureDisableFlashSwitch=false HighTemperatureDisableFlashLimit=480 HighTemperatureEnableFlashLimit=470 HighTemperatureDisableFlashChargeSwitch=false HighTemperatureDisableFlashChargeLimit=480 HighTemperatureEnableFlashChargeLimit=470 camera_temperature_limit=520 HighTemperatureControlVideoRecordSwitch=false HighTemperatureDisableVideoRecordLimit=550 HighTemperatureEnableVideoRecordLimit=520 ToleranceThreshold=50 ToleranceStart=480 ToleranceStop=460"

# 3) devices_config.json（电池温度允许区间放宽至 10-50℃）
for _file in $(hor_targets "devices_config.json"); do
    _orig=$(hor_pick "$_file") || continue
    mkdir -p "$MODPATH$(dirname "$_file")" 2>/dev/null
    sed -E -e 's/"battery\.temperate\.range"[[:space:]]*:[[:space:]]*"[^"]*"/"battery.temperate.range": "[100,500]"/g' \
        -e 's/"high\.capacity\.battery\.temperate\.range"[[:space:]]*:[[:space:]]*"[^"]*"/"high.capacity.battery.temperate.range": "[100,500]"/g' \
        -e 's/("high\.capacity\.threshold"[[:space:]]*:[[:space:]]*)[1-9][0-9]?([[:space:],}]|$)/\185\2/g' \
        "$_orig" > "$MODPATH$_file"
    hor_copy_context "$_file" "$MODPATH$_file"
done

# 4) charging_*.txt（纯 POSIX shell 将 >=330 的高温降流门限上移 +50）
for _file in $(hor_targets "charging_*txt"); do
    _orig=$(hor_pick "$_file") || continue
    mkdir -p "$MODPATH$(dirname "$_file")" 2>/dev/null
    while IFS= read -r _line || [ -n "$_line" ]; do
        _clean=$(printf '%s' "$_line" | tr -d '\r')
        case "$_clean" in
            *:=*|'#'*|'')
                printf '%s\n' "$_clean"
                ;;
            *,*,*)
                _c1=${_clean%%,*}
                _rest=${_clean#*,}
                _c1_trim=$(printf '%s' "$_c1" | tr -d ' \t')
                case "$_c1_trim" in
                    ''|*[!0-9]*)
                        printf '%s\n' "$_clean"
                        ;;
                    *)
                        if [ "$_c1_trim" -ge 330 ] && [ "$_c1_trim" -le 600 ]; then
                            printf '%s,%s\n' "$((_c1_trim + 50))" "$_rest"
                        else
                            printf '%s\n' "$_clean"
                        fi
                        ;;
                esac
                ;;
            *)
                printf '%s\n' "$_clean"
                ;;
        esac
    done < "$_orig" > "$MODPATH$_file"
    hor_copy_context "$_file" "$MODPATH$_file"
done

# 5) 权限收敛（odm 与 my_* 统一走 post-fs-data/service bind mount）
for _ov in system vendor product system_ext odm my_product my_stock my_heytap; do
    if [ -d "$MODPATH/$_ov" ]; then
        if command -v set_perm_recursive >/dev/null 2>&1; then
            set_perm_recursive "$MODPATH/$_ov" 0 0 0755 0644
        else
            find "$MODPATH/$_ov" -type d -exec chmod 0755 {} + 2>/dev/null
            find "$MODPATH/$_ov" -type f -exec chmod 0644 {} + 2>/dev/null
        fi
    fi
done

_hor_n=$(find "$MODPATH" -maxdepth 8 -type f \( -name 'sys_thermal*.xml' -o -name 'sys_high_temp_protect*.xml' \
    -o -name 'devices_config.json' -o -name 'charging_*.txt' \) 2>/dev/null | grep -v '/vendor_pristine/' | wc -l | tr -d ' ')
if [ "${_hor_n:-0}" -gt 0 ]; then
    ui_print "- 厂商热表与高温配置已安全改写: ${_hor_n} 个文件"
else
    ui_print "- 未匹配到厂商热表文件，将仅使用运行期温控解放"
fi
