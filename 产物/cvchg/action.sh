#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"
case "$0" in
    */*) _adir=${0%/*} ;;
    *)   _adir=. ;;
esac
MODDIR=$(cd "$_adir" 2>/dev/null && pwd)
[ -n "$MODDIR" ] || MODDIR=/data/adb/modules/cvchg

echo "========================================="
echo "  恒压充电控制 (OPPO Find X10 Pro Max)"
echo "========================================="
if [ -x "$MODDIR/bin/webui.sh" ] || [ -f "$MODDIR/bin/webui.sh" ]; then
    sh "$MODDIR/bin/webui.sh" status | awk -F= '
        $1=="MOD_VERSION"  { ver=$2 }
        $1=="DEV_MODEL"    { model=$2 }
        $1=="DEV_PLATFORM" { plat=$2 }
        $1=="CTL_PHASE"    { phase=$2 }
        $1=="SVC_PID"      { spid=$2 }
        $1=="ZW_PID"       { zpid=$2 }
        $1=="HOOK_LOADED"  { hk=$2 }
        $1=="CELL_SERIES"  { cs=$2 }
        $1=="VBAT_MV"      { vb=$2 }
        $1=="IBAT_MA"      { ib=$2 }
        $1=="PACK_MW"      { pmw=$2 }
        $1=="BATT_TEMP"    { bt=$2 }
        $1=="UI_SOC"       { soc=$2 }
        $1=="CHARGE_TYPE"  { ct=$2 }
        $1=="DYN_CAP"      { cap=$2 }
        $1=="LAST_TARGET_MA" { tgt=$2 }
        END {
            printf "版本: %s | 机型: %s (%s)\n", ver, (model!=""?model:"PMX110"), (plat!=""?plat:"MT6995")
            printf "状态: %s | 模式: %s | 拓扑: %sS\n", phase, (hk=="1"?"内核钩子+用户态":"纯用户态"), (cs!=""?cs:"1")
            printf "进程: service=%s cvchg=%s\n", spid, zpid
            printf "实时: %.1fW | %smV | %smA | %.1f°C | SOC %s%%\n", (pmw+0)/1000.0, vb, ib, (bt+0)/10.0, soc
            printf "协议: type=%s | Cap=%smA | Target=%smA\n", ct, cap, tgt
        }
    '
    echo "-----------------------------------------"
    echo "提示: 请在 KernelSU 管理器点击 WebUI 进行可视化调参与曲线查看。"
else
    echo "错误: 找不到 $MODDIR/bin/webui.sh"
fi
