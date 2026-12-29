# USB Debug Hider (ADB Keepalive) v1.2

当前方案（v1.2 / versionCode 2）：纯脚本模块，不是 Zygisk hook。

- `module.prop` + `service.sh` 两个运行时文件。
- 依赖系统设置 `adb_enabled=0`、`development_settings_enabled=0`（检测类 App 读到的就是关闭状态）。
- `service.sh` 等 `sys.boot_completed=1` 后延迟 4 秒，在最多 60×2 秒内发现 `init.svc.adbd != running` 就 `setprop ctl.start adbd` 保活 adbd，使 `adb shell` 仍可用；日志写 `/data/local/tmp/usb_debug_hider.log`。
- 母版必须保存上述两个 settings 为 0，否则模块本身不会改变设置值。

## 历史 v1.1（Zygisk hook）说明

- v1.1 通过 `zygisk/arm64-v8a.so` hook `Settings$Global/$Secure` 上报 0，`module.prop` 为 `USB Debugging Hider`（author `dev-agent`，e02d1a4f…）。
- 旧构建产物存在不一致：`/tmp/p2usb/module/zygisk/arm64-v8a.so`（52,056 B，sha256 `be15b5239d68ced66104a1f07bb330dce032a1bf31f9c23c80e0cfa1dd39d362`，与 16:45 前设备一致）与历史归档 `usb_debug_hider-v1.1.zip` 内的 `.so`（51,448 B，sha256 `4894a3bd3322bc110286d453e34275e1406cb192c87e1b69effd4aec425bff00`）不同；`SHA256SUMS.v1.1` 记的是旧 zip 值。
- 设备 5562 已在 16:45 左右替换为 v1.2 脚本方案；本仓库以 v1.2 为准，v1.1 Zygisk 仅作历史参考（旧 v1.0 曾有 ART 崩溃史）。
