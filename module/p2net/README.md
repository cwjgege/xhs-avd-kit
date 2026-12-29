# P2 网络痕迹治理 Magisk 模块（`p2net`）

目标：Android 14 / Redmi K40S `munch` 伪装（5562 / `emulator-5562`）。
本目录是**可部署模块目录**（尚未部署、未重启、未改设备）：`/tmp/p2net/module`
部署位置：`/data/adb/modules/p2net`（目录名与 `module.prop` 的 `id=p2net` 一致）。

覆盖范围：报告中的 **P0 必改 + 低风险 P1**
- 清 guest 全局 `http_proxy` / `global_http_proxy_host|port|exclusion_list` / `global_proxy_pac_url`（消除 `10.0.2.2:1082` 暴露）
- 关闭 Ethernet transport：`service call ethernet 13 i32 0`（`IEthernetManager.setEthernetEnabled(false)`），**不 down `eth0`**，不影响 MOBILE/WIFI
- `settings global data_roaming=0`
- `eth0`/`wlan0` IPv6 `accept_ra=0` / `autoconf=0`，flush `fec0::` 地址与 `fec0::/64`、RA 默认路由 `::/0 -> fe80::2`，保留 `fe80::`
- Wi-Fi 5GHz/802.11ax 需要 netsimd 启动参数（见下文，**需维护窗口重启共享 netsimd，本模块不改 netsimd**）

## 文件
| 文件 | 作用 |
|---|---|
| `module.prop` | Magisk 模块元数据（id=p2net, version 1.0.0） |
| `post-fs-data.sh` | 开机 post-fs-data：尽可能早地关闭 eth0/wlan0 RA/autoconf、flush fec0::（无 sleep，不阻塞启动） |
| `service.sh` | late_start service：等待 `sys.boot_completed=1`（最多 300s）+ 3s 稳定，再调用 `apply.sh`；若存在 `rolled_back` 标记则跳过 |
| `apply.sh` | 幂等应用入口（可手动执行；含备份、P0+P1、Ethernet 服务就绪重试、启动 guard） |
| `guard.sh` | 低频守护（首次等 10s，之后每 30s）：只在漂移时纠正代理/roaming/IPv6/Ethernet；遇 `rolled_back` 或模块目录消失退出 |
| `common.sh` | 共享函数（`log`/备份/`settings`/`ip`/`sysctl`/Ethernet/guard 启停） |
| `verify.sh` | 设备侧只读校验（`--expect applied|baseline`、`--allow-fec0`、`--wifi-ax`、`--ping`） |
| `rollback.sh` | 设备侧回滚（恢复 settings/Ethernet/IPv6 sysctl；停 guard；写 `rolled_back` 标记） |
| `README.md` | 本文件 |

运行期状态目录：`/data/adb/p2net/`
- `backup/`：首次运行前基线（`settings_*`、`ipv6_<if>_<accept_ra|autoconf>`），只写一次不覆盖
- `p2net.log`：操作日志（>256KB 自动截尾）
- `stage`：`lowrisk` / `ipv6` / `all`（缺省 `all`）
- `guard.pid`：守护 PID
- `rolled_back`：回滚标记；存在时 `post-fs-data.sh` / `service.sh` / `guard.sh` 均不再应用（`apply.sh` 会清除）

## 关键行为与幂等
1. **备份**：`apply.sh` 首次运行捕获 `settings global` 原始值；`post-fs-data.sh`/`apply.sh` 对每个接口在写 sysctl 前捕获原 `accept_ra/autoconf`。备份文件存在即不覆盖。回滚优先使用备份，无备份时回退 5562 已知基线（`10.0.2.2:1082`、`data_roaming=1`、`accept_ra=2/autoconf=1`、Ethernet enabled）。
2. **代理**：`http_proxy` 非 `:0/null/空` 时设为 `:0`；四个 `global_*proxy*` key 非空/非 `null` 才 delete。不改宿主 `127.0.0.1:1082` / `avd_host_proxy` / `adb emu proxy`。
3. **data_roaming**：仅当不是 `0` 时写 `0`。
4. **Ethernet**：先 `service check ethernet` 确认 `Service ethernet: found`，再 `service call ethernet 13 i32 0`；每次都用 `dumpsys ethernet` 检查 `Ethernet State: disabled`，最多重试 90s（1s 间隔），处理 system_server/EthernetTracker 启动时机；guard 每轮发现非 disabled 时再重试 15s。**只切换 EthernetTracker 的 `mEthernetState`，不下线/改名 `eth0`，MOBILE 的 CELLULAR 仍走 eth0。**
5. **IPv6**：按接口写 `/proc/sys/net/ipv6/conf/<if>/{accept_ra,autoconf}=0`（写后读回确认）；清理 `ip -6 addr flush dev <if> scope site`（失败则按 `fec0:` 地址逐条 `ip -6 addr del`）；按 `ip -6 route show table all` 找到每接口 table，删除 `fec0::/64` 以及 `default via fe80::2 ... proto ra`（必要时 flush 该 table `proto ra`）。保留 `fe80::` link-local 和 IPv4。
6. **guard**：默认 10s 首次、30s 周期；仅当发现漂移才修改并写日志（Wi-Fi 重连后 netd/wificond 把 `accept_ra` 刷回 2、RA 重新带来 fec0/默认路由、Ethernet 被重新 enabled、代理/roaming 被重写等）。`rollback.sh` 会先写标记并停止 guard。
7. **stage**：`lowrisk` 只做 P0（代理/roaming/Ethernet）；`ipv6`/`all` 额外做 IPv6。`post-fs-data.sh` 也按 `stage` 文件决定是否设 sysctl。缺省 `all`。

## 部署与使用（当前未执行）
前置：确认设备处于基线（5562 当前已确认 `verify_p2net.sh --expect baseline` 全 PASS；若曾用 `/tmp/p2net/scripts/apply_p2net.sh` 手动改过，请先回滚或确保首次备份捕获的是所需基线）。

```sh
# 部署到 5562（示例；目录名必须为 p2net）
adb -s emulator-5562 shell 'su -c "mkdir -p /data/adb/modules/p2net"'
adb -s emulator-5562 push /tmp/p2net/module/. /data/adb/modules/p2net/
adb -s emulator-5562 shell 'su -c "chmod 755 /data/adb/modules/p2net/*.sh"'
# 重启设备后生效（本模块不在本次任务中部署/重启）
```

手动立即应用（不重启，需 root；会清除 `rolled_back` 标记并启动 guard）：
```sh
adb -s emulator-5562 shell 'su -c "sh /data/adb/modules/p2net/apply.sh --stage all"'
# 只先试 P0：--stage lowrisk；不启 guard：--no-guard
```

## 校验
设备侧（只读，不修改状态）：
```sh
# applied（默认按当前 stage 严格校验；all/ipv6 含 IPv6 项）
adb -s emulator-5562 shell 'su -c "sh /data/adb/modules/p2net/verify.sh"'
# 只校验 P0 阶段（stage=lowrisk 自动跳过 IPv6 严格项）
adb -s emulator-5562 shell 'su -c "sh /data/adb/modules/p2net/verify.sh --expect applied"'
# 灰度：暂时允许 fec0/RA 路由残留（只 WARN）
adb -s emulator-5562 shell 'su -c "sh /data/adb/modules/p2net/verify.sh --allow-fec0"'
# Wi-Fi 5GHz/ax 完成后
adb -s emulator-5562 shell 'su -c "sh /data/adb/modules/p2net/verify.sh --wifi-ax --ping"'
# 回滚后基线
adb -s emulator-5562 shell 'su -c "sh /data/adb/modules/p2net/verify.sh --expect baseline"'
```

宿主侧参考脚本（`/tmp/p2net/scripts/`，本次未改）：
```sh
/tmp/p2net/scripts/verify_p2net.sh --serial emulator-5562 --expect applied
EXPECT_NO_FEC0=1 /tmp/p2net/scripts/verify_p2net.sh --serial emulator-5562 --expect applied
EXPECT_WIFI_AX=1 /tmp/p2net/scripts/verify_p2net.sh --serial emulator-5562 --expect applied
/tmp/p2net/scripts/verify_p2net.sh --serial emulator-5562 --expect baseline
```

查看状态/日志：
```sh
adb -s emulator-5562 shell 'su -c "cat /data/adb/p2net/p2net.log; echo ---; cat /data/adb/p2net/stage; echo ---; cat /data/adb/p2net/guard.pid"'
adb -s emulator-5562 shell 'su -c "settings get global http_proxy; settings get global global_http_proxy_host; settings get global data_roaming"'
adb -s emulator-5562 shell 'dumpsys ethernet | grep -m1 "Ethernet State:"'
```

## 回滚
```sh
# 默认 --stage all：停 guard、写 rolled_back、恢复 settings（备份优先/缺省 5562 基线）、
# Ethernet 13 i32 1 并等 ETHERNET agent、IPv6 sysctl 回 accept_ra=2/autoconf=1
adb -s emulator-5562 shell 'su -c "sh /data/adb/modules/p2net/rollback.sh"'
# 只看动作
adb -s emulator-5562 shell 'su -c "sh /data/adb/modules/p2net/rollback.sh --dry-run"'
# 只回滚 P0（保留 IPv6 sysctl）
adb -s emulator-5562 shell 'su -c "sh /data/adb/modules/p2net/rollback.sh --stage lowrisk"'
```
回滚后若想再次启用：`sh /data/adb/modules/p2net/apply.sh --stage all`（清除 `rolled_back` 并重启 guard）。
若永久移除模块：先执行上面的 `rollback.sh`，再删除 `/data/adb/modules/p2net`（或 Magisk 中移除）并重启；若直接删除模块不回滚，重启后 Ethernet/sysctl 会自动恢复，但 `settings` 里的代理清空与 `data_roaming=0` 会保留，需要手动恢复（`settings put global http_proxy 10.0.2.2:1082` 等）。
注意：IPv6 已 flush 的 `fec0::` 地址/路由需重连 Wi-Fi 或重启后由 RA 恢复；`rollback.sh` 只恢复 sysctl。

## netsimd 启动参数（需重启共享 netsimd，本模块不修改）
现状（同一串在两处，改一处必须同步另一处与测试）：
1. `/Users/apple/Desktop/instagram-console/service/src/avd_sdk_runtime.ts:130`
   `extra.push('-netsim-args','--wifi-ssid='+WIFI_SSID+' --wifi-password='+WIFI_PSK+' --wifi-beacon-interval=20');`
2. `/Users/apple/Desktop/instagram-console/service/tests/avd_sdk.test.ts:271`
   期望串 `--wifi-ssid=Xiaomi_5G_8A2C --wifi-password=munch2026home --wifi-beacon-interval=20`
3. guest `xhs_disguise/service.sh` 的 `WIFI_SSID="Xiaomi_5G_8A2C"` / `WIFI_PSK="munch2026home"` **不用改**。

netsimd 支持 `--wifi-mode <a|b|g|n|ac|ax>`（默认 `g`）、`--wifi-channel <int>`（默认 11），无 `--wifi-bssid`。
推荐（Wi-Fi 6 / 5GHz ch36 = 5180MHz）：
```text
--wifi-ssid=Xiaomi_5G_8A2C --wifi-password=munch2026home --wifi-beacon-interval=20 --wifi-mode=ax --wifi-channel=36
```
回退 1（Wi-Fi 5 / 5GHz）：`--wifi-mode=ac --wifi-channel=36`
回退 2（2.4GHz Wi-Fi 6，与 `_5G` 命名不一致，仅兜底）：`--wifi-mode=ax --wifi-channel=6`

**必须注意**：宿主机只有 1 个 netsimd 进程（当前 pid 42510），同时服务 5554(desk) 与 5562(p0acct)；修改/重启 netsimd 会同时影响 5554，必须排维护窗口；netsimd 由第一个启动的模拟器决定 AP 参数，参数改后需全部冷启动或重启 netsimd 才生效。改后验证：
```sh
EXPECT_WIFI_AX=1 /tmp/p2net/scripts/verify_p2net.sh --serial emulator-5562 --expect applied
adb -s emulator-5562 shell 'cmd wifi status'
```
预期 `Frequency: 5xxxMHz`（ch36=5180MHz）、`Wi-Fi standard` 6(ax)/5(ac)、Max/Link speed 明显 >54Mbps。BSSID 本地管理地址 `02:...`、WPA2-only、单 AP 扫描、固定 RSSI -50 仍无法靠 netsimd CLI 解决。

## 风险与未覆盖项
- **Ethernet 事务号**：`service call ethernet 13 i32 0` 对应 Android 14 `framework-connectivity-t` 的 `IEthernetManager.setEthernetEnabled(Z)`；系统/模块升级后事务号需复核（`service call` 失败会记 `warn`，`dumpsys ethernet` 仍 enabled）。开机到 `service.sh` 生效之间 ETHERNET agent 可能短暂存在；要冷启动首 App 就看不到需框架 hook。
- **adb/数据通路**：只调用 binder 禁用 EthernetTracker，不 down/改名 `eth0`，不动 adbd；verify 校验 `eth0 UP + 10.0.2.15/24`、MOBILE 仍 `InterfaceName: eth0`、WIFI/MOBILE agent 与 IS_VALIDATED。
- **代理**：清 guest 代理依赖宿主 `netsimd -> 127.0.0.1:1082` 出口保持；必须保留 `avd_host_proxy.ts` 与宿主代理，不要清宿主设置。若宿主改为非透明直连需重新确认。
- **IPv6（待 5556/实机验证）**：Android 14 WiFi 连接/重连时 netd/wificond 可能重置 `accept_ra=2`；guard 会每 30s 复查重设，但仍需确认 `dumpsys connectivity` 的 LinkProperties 是否随内核 flush 同步移除 `fec0::`/`fec0::3`/`::/0 -> fe80::2`。若不刷新，`verify.sh` 会 FAIL（可用 `--allow-fec0` 观察）；后续可在 5556 调整时序，或按 `/tmp/p2net/scripts/hook_design_notes.md` 做 App 侧 hook 过滤。禁用 RA 后 IPv6 默认路由消失，IPv4 仍是已验证主路径；保留 `fe80::`。
- **首次备份前提**：模块首次运行会把“运行前的 settings/sysctl”当作回滚基线；若部署到已手动改过的设备，回滚会回到已改状态。5562 当前已确认是基线。
- **guard 开销**：常驻 sh 进程每 30s 做轻量 settings/dumpsys/ip 检查，仅在漂移时修改并记日志；`rollback.sh` 会停止；模块目录被删除后下一轮自动退出。可用环境变量 `P2NET_GUARD_INITIAL` / `P2NET_GUARD_INTERVAL` 调试（Magisk service 环境默认 10s/30s）。
- **未覆盖（P2/P3）**：App API 级 `10.0.2.x`/`eth0`/`hwsim0`/MTU 0/ServerAddress/TcpBufferSizes/WifiInfo/DhcpInfo 隐藏（需 Zygisk/Java hook，见 `hook_design_notes.md`）；Wi-Fi 5GHz/ax（需 netsimd 参数与窗口）；BSSID/WPA2/单 AP/RSSI；`net.hostname`/本地管理 MAC（沿用现有设计）；ARP/邻居 QEMU MAC；Telephony APN/CellIdentity/信号强度；`wifi_country_code` 已有 xhs_disguise 管理。
- **不修改**：`/data`（本次任务运行时设备未改动）、5562/5554 未重启未部署、`~/xhs-avd-kit` 未改、MAC/serial/hostname 设计不变。
