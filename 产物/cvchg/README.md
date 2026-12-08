# OPPO Find X10 Pro Max 恒压充电与温控整合版 (`findx10pm-cvchg`)

面向 **OPPO Find X10 Pro Max（`PMX110` / 天玑 9600 Pro `MT6995` / ColorOS 17 / KernelSU）** 的一体化开源离线模块，将 **1S 单电芯 UFCS/PPS 恒压快充** 与 **ColorOS 动态温控 / 厂商热表松绑 / Horae 接管 / 游戏性能解放** 深度整合，仅需搭配 `OPGCE` 共 **2 个模块** 即可同时满足极致快充与流畅游戏体验。

## 核心架构与零冲突设计

| 子系统 | 负责内容 | 独占边界（零冲突保证） |
|---|---|---|
| **控充引擎 (`cvchg.sh` + `charger_wait`)** | 原装 80W UFCS / 三方 UFCS / 55W PPS 恒压闭环调流、1S 2:1 电荷泵 `IBUS` 对齐、智能温控 PI 闭环、充电曲线记录 | 独占 `/proc/oplus-votable/*` 投票器与可选 `shell_back/emul_temp` |
| **温控与游戏守护 (`thermald.sh`)** | 游戏前台停天玑温控服务 + `/proc/game_opt/disable_cpufreq_limit=1`、充电态协同压制系统温控、相机前台保护、过温分级兜底、95℃ 假温区自动过滤 | 独占 `/proc/shell-temp`、`game_opt`、温控服务与 `horae`，**绝不触碰任何 `oplus-votable` 与 `emul_temp`** |
| **厂商热表补丁 (`patch_vendor.sh`)** | 安装期安全改写 `charging_*.txt`（≥33℃ 上移 5℃）、`devices_config.json`（电池允许区间放宽至 10–50℃）、`sys_high_temp_protect*.xml` 与 `sys_thermal_config.xml`，开机通过 `bind mount` 精确挂载 | 原厂备份统一存于模块目录 `vendor_pristine/`，卸载时按 `.vendor_mounts` 精确 `umount`，**零外部残留** |

## v1.25.0-pmx110.1 更新要点

1. **一体化整合 ColorOS 温控精华**：内置 `thermald.sh`、`patch_vendor.sh` 与 `thermal_common.sh`，无需再单独安装 `ColorOS_Thermal`；首次安装自动检测并迁移旧版 `/data/adb/Thermal_ColorOs/game` 游戏名单。
2. **针对「不边充边玩 + 原装 80W UFCS」优化默认基线**：
   - `TH_GAME_WHILE_CHARGING=0`（默认关闭边充边玩解限，避免热量叠加）；
   - `TH_BATT_LIMIT_CHARGE=48`（高于 `cvchg` 默认 45℃ 闭环目标温留足调节余量，守在 50℃ 硬退回线之前）；
   - `TH_HORAE_ENABLE=1`（常驻禁 Horae 防 `cool_down` 锁流，打开相机自动回退保护）。
3. **四标签页毛玻璃 MIUIX WebUI 美化升级**：
   - 新增 **「温控」** 专属页面：实时温控态势卡、全套温控开关、过温阈值设置、游戏白名单管理（支持常用游戏一键添加与已安装应用扫描选择）；
   - **「总览」** 页新增温控态势快览条，**「诊断」** 页支持 `cvchg.log` 与 `thermald.log` 双日志切换及热表挂载数展示。
4. **卸载零残留保障**：`uninstall.sh` 统一终止全部 4 个进程、清零所有 votable 与内核节点、恢复被停温控服务与 `horae`/`wifi_sla` 持久属性、精确卸载全部 `bind mount` 厂商配置，且所有配置与备份均位于模块目录内。

## 推荐模块搭配

- **极简 2 模块组合**：`OPGCE`（游戏调度） + `findx10pm-cvchg`（原装 80W UFCS 恒压快充 + 游戏温控解放 + 厂商热表松绑）
- 如之前安装过独立版 `ColorOS_Thermal_v4.0_WebUI`，刷入本整合版后直接卸载独立版即可。

## 致谢

- 恒压快充核心：[`aapplle/op13-cvchg`](https://github.com/aapplle/op13-cvchg)
- ColorOS 温控与 Horae 思路：Arla07 · 海盐风
