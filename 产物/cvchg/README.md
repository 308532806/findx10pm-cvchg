# OPPO Find X10 Pro Max 恒压充电与温控整合版

专为 **OPPO Find X10 Pro Max（`PMX110` / 天玑 9600 Pro `MT6995` / ColorOS 17 / KernelSU）** 打造的一体化开源离线模块。将 **1S 单电芯 UFCS / PPS 恒压闭环快充** 与 **ColorOS 动态温控、厂商充电热表松绑、Horae 接管及游戏性能解放** 深度整合，仅需搭配 `OPGCE` 共 **2 个模块** 即可同时实现极致快充与流畅游戏体验。

---

## 核心特性

### 1. 1S 单电芯 UFCS / PPS 恒压闭环快充（纯用户态）
- **原装 80W UFCS 实测提速显著**：针对 `PMX110` 的 1S 8000mAh 硅碳单电芯架构校准功率与电流口径（`CELL_SERIES=1`、`CURR_REF=0`），在 70%–85% 中高电量段仍能稳定维持高功率并平滑切入 4.500V 恒压段，明显快于同电量原厂 SUPERVOOC。
- **纯用户态零内核风险**：面向 MT6995（Android 17）不加载不兼容的高通 `cvchg.ko`，无 vermagic 报错或内核崩溃隐患。
- **全自动后台曲线记录**：插电即自动记录高精度充电曲线，下次充电自动 `gzip -9` 归档并滚动保留最近 **50 份**；不打开 WebUI 零额外开销，随时可回看全维度交互曲线。
- **多重安全兜底**：45.0℃ 临界阻尼 PI 闭环温控、50℃ 滞回退回原厂、`4520mV` 硬红线与 `4535mV` 锁存保护。

### 2. 零冲突集成 ColorOS 温控、热表松绑与游戏解放
- **严格隔离硬件边界**：温控守护 `thermald.sh` 独占 `/proc/shell-temp`、`/proc/game_opt/disable_cpufreq_limit`、天玑/高通温控服务与 `horae`，**绝不触碰任何 `/proc/oplus-votable/*` 或 `emul_temp`**，与控充引擎 `cvchg.sh` 彻底零冲突。
- **厂商热表安全改写**：安装期自动改写 `charging_*.txt`（≥33℃ 高温段上移 5℃）、`devices_config.json`（电池允许温度区间放宽至 10–50℃）、`sys_high_temp_protect*.xml` 与 `sys_thermal_config.xml`，开机通过 `bind mount` 精确挂载（保留 SELinux 上下文）。
- **游戏高性能 + 相机保护**：内置默认游戏名单（**QQ飞车** `com.tencent.tmgp.speedmobile`、**王者荣耀** `com.tencent.tmgp.sgame`），支持 WebUI 快捷预设与已安装应用扫描添加；游戏超温先软降档（仅恢复 CPU 限频）再完全回退，前台打开相机自动恢复系统温控防录像掉帧，自动过滤 95℃ `cpu-hw-trip-*` 假温区。

### 3. 超低待机功耗与零休眠干扰
- **控充零轮询监听**：未插电时由静态 `charger_wait` 阻塞监听，CPU 占用近乎为 0。
- **温控 0-fork + 息屏 15s 深度休眠**：全链路 sysfs/procfs 采用 Shell 内置 `read -r` 消除子进程 fork；未插电息屏跳过游戏/相机/SoC 温区扫描，进入 15 秒深度休眠（普通用户态定时器，**不持唤醒锁**，不影响系统正常 Doze / Suspend 休眠）。
- **毫秒级事件唤醒**：插电或 WebUI 修改配置时立即向 `thermald.sh` 发送 `SIGUSR1` 打断休眠，响应延迟 `< 100ms`。

### 4. ColorOS 17 风格极简 3 页 WebUI
- **极简三页聚拢**：底部悬浮胶囊收束为 **「总览 · 控制 · 诊断」** 三键，总览首屏直接呈现实时功率、闭环温控条与充电会话曲线。
- **原生交互体验**：
  - 顶部主题按钮区分三态图标：**跟随系统（半圆对比） / 亮色（太阳） / 暗色（月亮）**；
  - 实时功率（默认 **1s**，可选 `0.5s / 1s / 2s / 5s`）与充电曲线（默认 **5s**，可选 `3s / 5s / 10s / 30s`）均通过 ColorOS 底部选择弹层一键直选，后台走轻量 `telemetry` 接口，切后台或关闭 WebUI 自动暂停；
  - 「控制」页通过原生分段器切换 **`充电控流` | `温控与游戏`**，低频充电项默认折叠，温控开关即拨即生效。

---

## 推荐搭配与安装说明

- **推荐极简 2 模块组合**：`OPGCE`（游戏调度） + 本模块（UFCS 恒压快充 + 游戏温控解放 + 厂商热表松绑），两者底层零重叠。
- **替换说明**：如曾安装独立版 `ColorOS_Thermal`，刷入本整合版后直接禁用或卸载独立版即可（首次安装会自动迁移旧游戏名单）。
- **在线更新与上游同步**：模块内置 KernelSU `updateJson` 与 `CHANGELOG.md`，可在 KernelSU 模块页直接查看更新日志并一键更新；仓库配置了 GitHub Actions 每日巡检上游 `aapplle/op13-cvchg`，无冲突且通过 PMX110 不变量与打包门禁后自动发版（遇冲突则安全拦截并自动创建 Issue）。
- **零残留卸载**：所有配置、运行态文件与原厂热表备份（`vendor_pristine/`）均收口在模块目录内；卸载时自动终止全部进程、清零所有节点、恢复系统温控服务与 `horae` / `wifi_sla` 持久属性，并精确 `umount` 全部挂载点。

---

## 致谢

- 恒压快充核心：[`aapplle/op13-cvchg`](https://github.com/aapplle/op13-cvchg)
- ColorOS 温控与 Horae 方案参考：Arla07 · 海盐风
