# 更新日志 (Changelog)

## v1.25.4-pmx110.1 (2026-12-08)
- **修复「温控」页开关显示为灰色的视觉 Bug**：原温控开关仅更新了 `aria-checked` 未同步切换 `.on` 样式类，导致后台实际已开启但界面显示为关闭；现已统一复用 `setSwitch` 并在 CSS 中双保险兼容 `[aria-checked="true"]`。

## v1.25.3-pmx110.1 (2026-12-08)
- **修复底部悬浮导航栏第 4 项被遮挡**：将 `.floating-nav` 网格列数从 3 列修正为 4 列（`repeat(4, minmax(0, 1fr))`），四个标签页单行等宽完整显示。
- **修复安装期厂商热表未改写（显示「热表 0」）**：修复 `customize.sh` 调用 `bin/patch_vendor.sh` 时未传递 `$MODPATH` 环境变量导致的跳过问题，并在 `patch_vendor.sh` 内部增加路径自推兜底；重刷重启后即可正常挂载改写后的厂商充电热表。
- **优化界面视觉与信息密度**：移除 MT6995 纯用户态模式下顶部常驻的蓝色提示横幅（避免占屏与误导），精简总览页温控快览条与状态标签排版，避免小屏文字截断换行。

## v1.25.2-pmx110.1 (2026-12-08)
- **KernelSU 在线更新支持**：配置 `updateJson` 与 `CHANGELOG.md`，可在 KernelSU 模块页直接查看更新日志并一键更新。
- **上游自动同步工作流**：新增 GitHub Actions 每日巡检上游 `aapplle/op13-cvchg`，自动 3-way 合并核心控充引擎、通过全套语法与打包门禁后自动发布 Release 并更新 `update.json`（若检测到冲突则自动开 Issue 提醒，绝不推送异常包）。

## v1.25.1-pmx110.1 (2026-12-08)
- **内置默认游戏名单**：默认加入 QQ飞车（`com.tencent.tmgp.speedmobile`）与 王者荣耀（`com.tencent.tmgp.sgame`），WebUI 同步加入 QQ飞车快捷预设。
- **超低功耗后台优化**：`thermald.sh` 全链路 sysfs/procfs 改为 POSIX 内置 `read -r`（0-fork）；未插电息屏自动进入 15 秒深度休眠（不持唤醒锁，不影响手机正常 Doze/Suspend 休眠）；插电由 `service.sh` 发 `SIGUSR1` 毫秒级唤醒。
- **原生极简 UI 配色**：移除卡片渐变光晕，改为贴近 ColorOS / MIUIX 原生系统设置的纯净中性卡片、1px 细边框与克制胶囊选中态。

## v1.25.0-pmx110.1 (2026-12-08)
- **一体化整合 ColorOS 温控与游戏解放**：内置 `thermald.sh`、`patch_vendor.sh` 与 `thermal_common.sh`，涵盖游戏停温控/解频、充电协同、Horae 接管、相机保护、95℃ 假温区过滤与厂商热表安全改写；严守边界，绝不触碰 `oplus-votable` 与 `emul_temp`。
- **四标签页 WebUI**：新增「温控」专属页（态势卡、开关、阈值、游戏名单与已安装应用扫描）与「诊断」双日志源切换。
- **卸载零残留**：所有配置与原厂热表备份收口于模块目录内，`uninstall.sh` 精确卸载全部 bind mount 并还原系统温控与持久属性。

## v1.24.5-pmx110.1 (2026-12-08)
- 基于 `aapplle/op13-cvchg v1.24.5` 完成 OPPO Find X10 Pro Max（`PMX110` / MT6995 / ColorOS 17 / 1S 单电芯 8000mAh）初始适配。
