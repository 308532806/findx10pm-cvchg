# 恒压充电模块 `cvchg` — OPPO Find X10 Pro Max (`PMX110`) 适配版

- **适用设备**：OPPO Find X10 Pro Max（`PMX110` / 天玑 9600 Pro `MT6995` / ColorOS 17 / Android 17 / KernelSU & Magisk）
- **电池拓扑**：1S 单电芯 8000mAh（29.76Wh）硅碳电池 + 2:1 电荷泵
- **协议分工**：接管 **UFCS（`15`）** 与 **PPS（`8`）** 恒压控流 + 速度型 PI 闭环温控；**SVOOC（`14`）**、**PD（`6`）** 与系统旁路充电（PLC）自动交还原厂。
- **默认模式**：纯用户态控充模式（不捆绑高通 SM8750 的 `cvchg.ko`）；若自行编译 `MT6995` 对应 `cvchg.ko` 放入 `bin/cvchg.ko` 可自动启用可选内核钩子。

## 关键默认参数（PMX110 保守安全基线）

| 类别 | 参数 | 默认值 | 说明 |
| --- | --- | --- | --- |
| 电池拓扑 | `CELL_SERIES` | `1` | `1`=1S 单电芯（PMX110），`2`=2S 双电芯 |
| 电流口径 | `CURR_REF` | `0` | `0`=自动（1S 2:1 CP 自动对齐 IBUS），`1`=IBUS，`2`=IBAT |
| 电流上限 | `CAP_MAX` | `7300` | 全局上限 mA（对应 80W @ 11V，范围 `500..13700`） |
| PPS 上限 | `PPS_CAP_MAX` | `5000` | PPS 上限 mA（对应 55W @ 11V，范围 `500..5000`） |
| 恒压目标 | `SETPOINT` | `4500` | UFCS 恒压目标 mV（确认本机原厂 `fv_mv` 后可在 WebUI 微调） |
| PPS 目标 | `PPS_SETPOINT` | `4480` | 无 `cvchg.ko` 时强制 `<=4490 mV`，防撞原厂 4500mV 阶梯掉 5V |
| 过压保护 | `VOLT_MAX` / `HARD_RED` / `FAILSAFE` | `4510 / 4520 / 4535` | 急降 / 硬红线 / 过压锁存 `CHG_DISABLE=1` |
| 闭环温控 | `THERMAL_TARGET` | `450` | 目标电池温度 `45.0°C`（`0.1°C` 单位，范围 `300..500`） |
| 高温退回 | `ENGAGE_MAX_TEMP` / `ENGAGE_RESUME_TEMP` | `500 / 480` | `>=50.0°C` 释放全部强控交还原厂，`<=48.0°C` 恢复 |
| 壳温注入 | `SHELL_TEMP_INJECT` | `0` | 默认关闭，确保与 `ColorOS_Thermal` 温控模块无冲突 |

## 与 `ColorOS_Thermal_v4.0_WebUI` 共存说明

- 保持温控模块 `HORAE_SPOOF=0`、本模块 `SHELL_TEMP_INJECT=0`。
- 本模块每 5 秒自动巡检 `UFCS_CURR`/`PPS_CURR`/`COOL_DOWN`/`FV_MAX`/`GAUGE_UPDATE`，即使温控模块热重载清理过节点也会立即无感自愈。
