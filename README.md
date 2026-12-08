# OPPO Find X10 Pro Max（`PMX110`）多协议恒压快充控制模块 `cvchg`

基于开源项目 [`aapplle/op13-cvchg`](https://github.com/aapplle/op13-cvchg)（GPL-2.0）深度适配 **OPPO Find X10 Pro Max（`PMX110` / 天玑 9600 Pro `MT6995` / ColorOS 17 / Android 17 / KernelSU & Magisk）**，当前版本 `v1.24.5-pmx110.1`（`versionCode=91`）。

---

## 针对 OPPO Find X10 Pro Max (`PMX110`) 的核心适配改动

相比原版面向一加 13（`PJZ110` / 骁龙 8 至尊版 SM8750 / 2S 双电芯 / 100–150W）的设计，本适配版针对 `PMX110` 硬件与系统特性完成了以下关键改造：

1. **1S 单电芯硅碳电池拓扑适配（8000mAh / 29.76Wh）**
   - 新增 `CELL_SERIES` 配置项（默认 `1` = 1S 单电芯，兼容切换 `2` = 2S 双电芯），修正 WebUI 实时功率与历史 CSV 曲线积分公式为 `CELL_SERIES × vbat × ibat`，消除原版硬编码 `2×` 导致 1S 设备功率翻倍误报的问题。
   - 新增 `CURR_REF` 控制电流口径（默认 `0` = 自动识别）：在 1S 2:1 电荷泵高压快充下（`VBUS ≥ 6.5V` 且 `IBAT ≥ 1.5×IBUS`），控制环自动以 `wired_ibus_ma` 对齐 `UFCS_CURR` / `PPS_CURR` 投票单位，修复 `FAILSAFE`、`HARD_RED`、`EMERG`、PPS 跟踪包络与温控 Anti-Windup 因 `IBAT≈2×IBUS` 产生的量纲错配；电池截止判定（`TERM_CURR`）与曲线记录仍保留真实电池电流 `ibat_ma`。
2. **PMX110 充电功率与安全电压基线**
   - 匹配 PMX110 官方规格（80W 超级闪充 / 80W UFCS / 44W 三方 UFCS / 55W PPS / 13.5W PD）：默认 `CAP_MAX=7300 mA`（80W @ 11V）、`PPS_CAP_MAX=5000 mA`（55W @ 11V）；Timer Reset 降档检测门槛改为按 `cap_current` 自适应（覆盖 44W–80W 充电头）。
   - 采用 1S 硅碳电芯保守安全电压基线：`SETPOINT=4500 mV`、`PPS_SETPOINT=4480 mV`（未加载 `cvchg.ko` 时强制安全钳位 `≤4490 mV`，避免撞原厂 4500 mV 阶梯退出掉 5V）、`VOLT_MAX=4510 mV`、`HARD_RED=4520 mV`、`FAILSAFE=4535 mV`、`FV_TARGET=4500 mV`。确认本机原厂满充 `fv_mv` 后可在 WebUI 解锁高压参数按需微调。
3. **MT6995 / ColorOS 17 纯用户态无报错运行 + 可选 `cvchg.ko` 兼容**
   - **移除原版 SM8750 预编译 `cvchg.ko`**：原版 `.ko` 绑定高通 SM8750 Linux 6.6 `vermagic` 与符号 CRC，无法在天玑 9600 Pro (`MT6995`) Android 17 内核加载。
   - 默认运行于**纯用户态控充模式**（`FULL_HOOK_ENABLE=0`、`LADDER_HOOK_ENABLE=0`），通过 `/proc/oplus-votable` 完整实现 UFCS/PPS 恒压控流、速度型 PI 闭环温控、50°C 高温滞回退回、系统旁路（PLC）让渡与 `charger_wait` 零轮询插电监听。
   - 若后续在 `MT6995` 对应内核树下自行编译 `cvchg.ko` 放入 `bin/cvchg.ko`，`service.sh` 会自动校核 `vermagic` 匹配后加载并启用内核钩子（`pdo_hook` 为高通 ADSP 专属，在 MTK 平台自动安全跳过）。
4. **ColorOS 17 / KernelSU 路径兼容与 `ColorOS_Thermal` 共存加固**
   - 全脚本统一注入 `PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"`，并自动探测 `/sys/devices/virtual/oplus_chg` 与 `/sys/class/oplus_chg` 双路径；当 `adapter_power` / `cpa_power` 仅单节点可读时自动降级兼容。
   - 默认关闭 `SHELL_TEMP_INJECT=0`，避免与 `ColorOS_Thermal_v4.0_WebUI`（`HORAE_SPOOF=0`）的 `emul_temp=0` 清理逻辑冲突；并在 `rearm_active_forces` 中纳入 `GAUGE_UPDATE` 巡检自愈，确保两者长期稳定共存。
   - 新增 KernelSU 管理器快捷按钮脚本 `action.sh`，点击即可快速查看实时功率、温控与接管状态。

---

## 目录结构

```text
.
├── src/
│   ├── cvchg.sh                用户态主控脚本（与 产物/cvchg/bin/cvchg.sh 字节一致）
│   ├── cvchg.c                 可选内核辅助模块源码（支持 MT6995/SM8750，需对应内核树编译）
│   ├── charger_wait.c          静态无 libc 的 aarch64 netlink uevent 零轮询插电监听源码
│   └── build.sh                编译、门禁校验与打包脚本
├── 产物/
│   ├── cvchg/                  KernelSU / Magisk 模块根目录
│   │   ├── module.prop         模块元信息（v1.24.5-pmx110.1 / versionCode=91）
│   │   ├── action.sh           KernelSU 管理器快捷状态查看脚本
│   │   ├── customize.sh        安装自检、权限设置与覆盖升级配置/日志保留
│   │   ├── service.sh          开机自启守护（防双开、可选 ko vermagic 校验、charger_wait -> cvchg.sh）
│   │   ├── post-fs-data.sh     启动早期清理残留节点、锁与瞬态状态文件
│   │   ├── uninstall.sh        停服、清钩子、还原壳温、rmmod cvchg、释放全部节点
│   │   ├── cvchg.conf          PMX110 默认配置文件
│   │   ├── README.md           模块侧使用说明
│   │   ├── lib/common.sh       公共库（动态路径探测、1S/2S 校验、原子配置读写、9+3 votable）
│   │   ├── bin/
│   │   │   ├── charger_wait    静态 aarch64 零轮询插电监听二进制（0755）
│   │   │   ├── cvchg.sh        主控脚本副本（与 src/cvchg.sh 字节一致）
│   │   │   └── webui.sh        WebUI 后端 CLI
│   │   └── webroot/            MIUIX 风格三页 WebUI（index.html / style.css / app.js）
│   └── charger_wait            顶层静态二进制副本
└── LICENSE                     GNU General Public License v2.0
```

---

## 打包与安装

### 快速打包（纯用户态模式）

```bash
./src/build.sh --pack-only
```

生成的可刷入模块包位于 `产物/cvchg-v1.24.5-pmx110.1.zip`（同时会在 GitHub Releases 中提供直接下载）。

### 安装步骤

1. 在 KernelSU（或 Magisk / APatch）管理器中刷入 `cvchg-v1.24.5-pmx110.1.zip` 并重启手机。
2. 重启后可在 KernelSU 管理器点击本模块的 **WebUI** 查看实时功率、温度、协议与充电曲线，或点击 **操作（Action）** 快速查看状态摘要。
3. 如同时使用 `ColorOS_Thermal_v4.0_WebUI`，请保持温控模块 `HORAE_SPOOF=0` 且本模块 `SHELL_TEMP_INJECT=0`。

---

## 许可证与致谢

本项目基于 [`aapplle/op13-cvchg`](https://github.com/aapplle/op13-cvchg) 进行适配与二次开发，继续以 **GNU General Public License v2.0（GPL-2.0-only）** 发布，许可证全文见 [LICENSE](LICENSE)。

- Original work Copyright (C) 2025 aapplle
- OPPO Find X10 Pro Max (`PMX110`) adaptation Copyright (C) 2026 308532806

> **免责声明**：本模块会写入 `/proc/oplus-votable` 并接管第三方 UFCS/PPS 充电控流，依据 GPL-2.0 第 15、16 条按「原样」提供，不附带任何担保。请勿在未验证原厂电池规格的情况下盲目提高高压阈值。
