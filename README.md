# xhs-avd-kit

macOS 上批量创建「已 root / 可伪装多种机型 / 可切换 SIM 运营商」Android 模拟器（AVD）的小工具集。

核心思路：**母版 AVD 克隆 + profile**。母版里已经装好 Magisk / Zygisk Next / Zygisk Assistant / `xhs_disguise` 模块
（10 套机型档案：9 套 Android 15 + Redmi K40S 的 Android 14 专属档案；另含隐藏 qemu 痕迹 + 每台唯一 MAC/hostname/蓝牙名/IMEI/基带/NFC 特性 + 随机默认 GPS 坐标）；
`create_avd.sh` 克隆母版并按 profile 生成 SIM（随机 IMSI/ICCID）、随机 GPS 坐标与蓝牙 MAC；
`start_avd.sh` 启动时把 profile id 通过 `androidboot.qemu.profile` 传给 guest，模块在 zygote 启动前及开机后
把**整套区域信号**（系统语言/locale、时区、运营商与 SIM 国家码、首选 APN、Wi-Fi 国家码、厂商地区字段）设成对应地区
并持续守护：选 `cn_xhs` 全量保持中国，选 `us_tiktok` 全量切成美国；启动后注入默认 GPS 坐标。

## 目录结构

```
create_avd.sh            从母版克隆新 AVD（支持 --profile / --device / --ram / --cores）
start_avd.sh             启动 AVD（自动带 profile/device 参数），首次启动自动 provision
profiles/
  cn_xhs.env             中国区（中国移动 460/00, zh-CN, Asia/Shanghai）
  us_tiktok.env          美区（T-Mobile 310/260, en-US, America/Los_Angeles）
sim/
  cn_mobile.icc.xml      SIM 卡 ICC 配置（IMSI 前缀 46000，ICCID 前缀 89860012，+86 号码，EF_AD 声明 MNC 2 位）
  tmobile_us.icc.xml     SIM 卡 ICC 配置（IMSI 前缀 310260，ICCID 前缀 89012602，+1 号码，美区 FPLMN，EF_AD 声明 MNC 3 位）
  numeric_operator.xml   运营商 numeric → 名称表（中国移动 46000 / T-Mobile 310260）
module/xhs_disguise/     母版里 /data/adb/modules/xhs_disguise 的源文件
  module.prop
  devices/*.prop         10 套机型档案（Pixel 7/8/9、小米 14、Redmi Note 13 Pro 5G、Redmi K40S、
                         三星 Galaxy S24/S23、索尼 Xperia 1 V/1 VI；K40S 为 Android 14/HyperOS 2，
                         建议搭配 Android 14 母版，其余 9 套使用 Android 15 母版）
  post-fs-data.sh        按 androidboot.qemu.device 应用机型档案 + qemu 清理 + 按 profile 预置区域/语言/时区/运营商/SIM 属性 + 按 serial 派生 IMEI 并补丁 RIL 库 + NFC 属性
  service.sh             boot 后 qemu 清理 + 按 profile 设置并守护区域（locale/时区/运营商/Wi-Fi 国家码/时间格式）+ 按 serial 生成 MAC/hostname/蓝牙名 + 纠正 baseband
  system/etc/permissions/  NFC / USB 特性 XML（android.hardware.nfc*.xml、android.hardware.usb.{host,accessory}.xml，Magisk 覆盖 /system）
```

## 前置条件

- macOS + Android SDK（默认 `~/Library/Android/sdk`，可用 `ANDROID_SDK_ROOT` 覆盖）
- 一个**母版 AVD**（默认 `rooted_xhs`）：
  - Magisk ramdisk: `~/rooted_xhs_magisk_ramdisk.img`（可用 `RAMDISK` 覆盖）
  - 已装 Zygisk Next（just_umount 模式）+ Zygisk Assistant
  - `/data/adb/modules/xhs_disguise/` = `module/xhs_disguise/` 里的文件
- 母版**不要先登录小红书**（deviceId/did 是设备级的，克隆后会复用）
- **克隆/改 SIM 配置前先停掉母版模拟器**：emulator 退出时会把它内存里的 ICC 写回 AVD 目录，
  停机状态下改的 `modem_simulator/iccprofile_for_sim0.xml` 才会被下次启动读到。

## 快速开始

```bash
# 1) 新建一台中国区模拟器（克隆母版 + 中国移动 SIM；机型默认自动随机）
./create_avd.sh xhs_cn_1 --profile cn_xhs
# 也可指定机型：--device xiaomi14 / pixel8 / galaxy_s24 / xperia_1_vi ...
# 可选机型：pixel7 pixel8 pixel9 xiaomi14 redmi_note13_pro redmi_k40s galaxy_s24 galaxy_s23 xperia_1_v xperia_1_vi
# 注意：redmi_k40s 使用真 Android 14 母版（rooted_xhs_a14 / template-a14），其余机型使用 Android 15 母版

# 2) 启动（后台；首次会自动 provision：随机 android_id、时区、清 XHS 数据、校验运营商）
./start_avd.sh xhs_cn_1 --port 5556

# 3) adb 连上去
adb -s emulator-5556 shell 'getprop gsm.operator.numeric'   # 46000
```

美区：
```bash
./create_avd.sh tiktok_us_1 --profile us_tiktok --ram 2G --cores 2
./start_avd.sh tiktok_us_1 --port 5558 --headless
```

## profile 字段

`profiles/<id>.env`：

```
PROFILE_ID=cn_xhs      对应 -append-userspace-opt androidboot.qemu.profile=<PROFILE_ID>
SIM_ID=cn_mobile       对应 sim/<SIM_ID>.icc.xml
SIM_MCC=460
SIM_MNC=00
SIM_ISO=cn
SIM_ALPHA=中国移动
LOCALE=zh-CN
TZ=Asia/Shanghai
GPS_CENTER_LAT=31.2304  默认 GPS 中心纬度（克隆时在附近随机取点）
GPS_CENTER_LON=121.4737 默认 GPS 中心经度
# GPS_RADIUS_KM=6       可选，随机半径（km），默认中国 6 / 美区 10
```

`create_avd.sh` 每次克隆会重新随机生成 SIM 的 IMSI（保留 MCC+MNC 前缀）与 ICCID（保留前 8 位并重算
Luhn 校验位），把创建时选定的机型写入 `profile.env` 的 `DEVICE_ID`（创建后不可改），并写入：

- `GPS_LAT` / `GPS_LON`：在 profile 中心（`GPS_CENTER_LAT/LON`）的城市圈内随机取点（可随时手动修改，下次启动生效）
- `BLUETOOTH_MAC`：该机蓝牙 MAC（同时写入 AVD 目录的 `netsim.ini`；netsimd 读取时字节序反转，guest 里显示的就是这里的值）
- `SERIAL=26<12位十六进制>`：该机序列号（模块据此派生 IMEI / Wi-Fi MAC / hostname / 蓝牙名）

新增地区：复制一个 `.env` → 准备 `sim/<SIM_ID>.icc.xml`（改 `<CIMI>` 的 IMSI、`<CCID>` 与 EF_B0 的 ICCID、
MSISDN/MBDN 和 EF_FPLMN；EF_AD 最后一字节是 MNC 长度，2 位 MNC 用 `144,0,01000002`，3 位 MNC 用 `144,0,00000003`）→
在 `sim/numeric_operator.xml` 加一条 → 在 `module/xhs_disguise/post-fs-data.sh` 和 `service.sh` 的
`case "$PROFILE"` 里各加一套区域映射（`P_MCC/P_MNC/P_ISO/P_ALPHA/P_LOCALE/P_LANG/P_COUNTRY/P_TZ/P_TIME_12_24`）。

## 工作原理

1. **create_avd.sh**
   - `cp -c -R` 克隆 `~/.android/avd/<template>.avd`（APFS 写时复制，秒级）
   - 重写 `<name>.ini`、清理 `hardware-qemu.ini` / 快照 / 锁文件（避免带上母版瞬时状态）
   - 覆盖 `modem_simulator/iccprofile_for_sim0.xml`（SIM/IMSI）和 `numeric_operator.xml`
   - 写 `<name>.avd/profile.env`（含随机 `GPS_LAT/GPS_LON`、`BLUETOOTH_MAC`、`SERIAL=`）
   - 写 `<name>.avd/netsim.ini` 的 `bluetooth.address`（反序写入，guest 看到的是 `BLUETOOTH_MAC`）
2. **start_avd.sh**
   - `emulator -avd <name> -port <port> ...`，并追加
     `-append-userspace-opt androidboot.qemu.profile=<PROFILE_ID>`（guest 里是 `ro.boot.qemu.profile`）
   - **区域预置（post-fs-data，zygote 启动前）**：按 profile 写入 `persist.sys.locale/language/country`、
     `ro.product.locale*`、`persist.sys.timezone`、`persist.sys.wifi.country_code`、`gsm.operator.*` /
     `gsm.sim.operator.*`、`debug.tracing.mcc/mnc`，以及厂商地区字段（Pixel `ro.boot.hardware.coo`、
     小米 `ro.miui.region`、三星 `ro.csc.*`）；因此首次开机系统语言就是目标地区，无需再重启一次
   - **区域守护（service.sh）**：等 `sys.boot_completed` 后同步 `settings system_locales`、`time_12_24`、
     `global auto_time_zone=0`（避免模拟器按宿主机时区自动改写）、`global wifi_country_code`，并用 root 执行
     `cmd wifi force-country-code enabled <US|CN>`；之后在守护循环里检查并纠正 `gsm.*`、locale、时区、Wi-Fi 国家码
   - **守护循环**：telephony 在飞行模式/信号事件后可能把 `gsm.*` 刷回模拟器默认值，service.sh 每 20 秒检查一次并重新写回 profile 的值
   - 开机完成后读 `profile.env` 的 `GPS_LAT/GPS_LON`，通过 `adb emu geo fix <lon> <lat>` 注入（每次启动都执行）
   - 首次启动（没有 `.provisioned`）还会：`settings put secure android_id <random>`、
     `setprop persist.sys.locale`（兜底；正常由模块 post-fs-data 首启前写好）、`pm clear com.xingin.xhs`
3. 因为 profile 参数每次启动都带，**重启后配置不变**。
4. 模块 `post-fs-data.sh` / `service.sh` 还会做设备标识随机化：

| 标识 | 生成方式 | 说明 |
|---|---|---|
| SIM IMSI/ICCID | 克隆时随机（保留运营商前缀 / 前 8 位）+ Luhn | `create_avd.sh` 与工作台 `cloneTemplate` 都有 |
| 序列号 | `26` + 12 位随机十六进制 | 写 `profile.env`，作为其他派生值的种子 |
| IMEI | `35` + serial 中 12 位十六进制映射成数字 + Luhn | `post-fs-data.sh` 改 guest `/vendor/lib64/libril-modem-lib.so` 里 `getImei` 的 8 条立即数指令，再把副本 `bind` 到原位（SELinux `vendor_file`）；底包不匹配时自动跳过 |
| 蓝牙 MAC | `netsim.ini` 随机单播/本地管理地址 | `netsimd` 按大端读、Android 反序显示，脚本已反序写入；guest `settings get secure bluetooth_address` 即 `BLUETOOTH_MAC` |
| eth0 / wlan0 MAC、hostname、蓝牙名 | 由 serial 派生 | `post-fs-data.sh` + `service.sh` |
| 基带 | 机型档案 `gsm.version.baseband` | 4 套缺失档案已补（小米 14 / Redmi Note 13 Pro / Xperia 1 V / 1 VI），Pixel 7/8/9 的 `-1111111` 占位后缀已换掉；框架启动后会写回 `1.0.0.0`，`service.sh` 在 boot 后及守护循环里再纠正 |
| GPS | `profile.env` 的 `GPS_LAT/GPS_LON` | 每次 `start_avd.sh` / 工作台启动后 `adb emu geo fix`；可手改 |
| 区域 / 语言 / 时区 / Wi-Fi | profile 内置映射（`cn_xhs` / `us_tiktok`） | 系统语言与 `am get-config` locale、时区、SIM 运营商/IMSI/ICCID/号码/国家码、首选 APN、Wi-Fi 国家码、厂商地区字段全部跟随 profile；`auto_time_zone=0` 防止被宿主机时区改写 |
| NFC | Magisk 覆盖 `android.hardware.nfc*.xml` + `ro.hardware.nfc_nci=nxp` | 无 NFC 控制器：`pm list features` 能看到 NFC 特性，但 `NfcAdapter` 仍为 null，无真实读卡能力 |
| USB | Magisk 覆盖 `android.hardware.usb.host.xml` / `android.hardware.usb.accessory.xml` | 伪装把 `ro.boot.qemu` 置 0 后 SystemServer 不再因 `isEmulator` 启动 UsbService，镜像本身也没声明 USB 特性；补上真机本就有的特性让 usb 服务照常启动、`UsbManager` 非空（否则 Android 14 设置首页读电池摘要时 NPE 闪退） |

## 已验证 (2026-12)

- 设备标识（`serialno=26AABBCCDDEEFF` 的测试机）：`getDeviceId` / `getImeiForSlot` = `350011223344553`
  （由 serial 派生、Luhn 校验合法）；`gsm.version.baseband` = 档案里的 `MPSS.DE.6.0-00013-SM8650-1`；
  `ro.hardware.nfc_nci=nxp`，`pm list features` 含 `android.hardware.nfc` / `.hce` / `.hcef`；
  `adb emu geo fix` 返回 `OK`。
- 蓝牙 MAC：`netsim.ini` 写 `bluetooth.address = 12:34:56:78:9A:BC` 时，guest
  `settings get secure bluetooth_address` = `BC:9A:78:56:34:12`（确认字节序相反，克隆脚本已按反序写）。

- `cn_xhs` 克隆机（t_cn）启动后：
  `gsm.operator.numeric=46000`、`gsm.operator.alpha=中国移动`、`gsm.operator.iso-country=cn`、
  `gsm.sim.operator.numeric=46000`、`debug.tracing.mcc=460`、`mnc=00`。
- 飞行模式 on/off 后，`gsm.sim.operator.numeric` 保持 46000（来自修好的 ICC/EF_AD）；
  `gsm.operator.*` 被守护循环纠正回 46000 / 中国移动。
- 冷启动（杀 emulator 再 `start_avd.sh`）后以上值依旧生效。

### 区域一致性验证（2026-12）

- 美区首启克隆（Xiaomi 14 / Pixel 7 / Galaxy S23）：`persist.sys.locale=en-US`、
  `ro.product.locale=en-US`、`am get-config` 含 `mcc310-mnc260-en-rUS`、
  `settings system_locales=en-US`、`time_12_24=12`、`persist.sys.timezone=America/Los_Angeles`（重启后仍保持）、
  `cmd wifi get-country-code` 与 `persist.sys.wifi.country_code=US`、
  `gsm.operator.numeric=310260` / `alpha=T-Mobile` / `iso-country=us`、
  `dumpsys isub`：`mcc=310 mnc=260`、`iccId=890126…`、`carrierName=T-Mobile`，
  `dumpsys telephony.registry`：`rRplmn=310260`，首选 APN 为 `T-Mobile US LTE`；
  Pixel `ro.boot.hardware.coo=US`、小米 `ro.miui.region=Global`、三星 `ro.csc.*=USA/US/XAA`。
  全量 `getprop` 扫描无中国地区残留。
- 中国区首启克隆（Galaxy S23）：`persist.sys.locale=zh-CN`、`am get-config` 含 `mcc460-…-zh-rCN`、
  `settings system_locales=zh-CN`、`time_12_24=24`、`persist.sys.timezone=Asia/Shanghai`、
  `cmd wifi get-country-code=CN`、`gsm.operator.numeric=46000` / `alpha=中国移动` / `iso-country=cn`、
  `dumpsys isub`：`mcc=460 mnc=00`、`iccId=898600…`、`carrierName=中国移动`，
  `dumpsys telephony.registry`：`rRplmn=46000`，首选 APN 为 `中国移动 (China Mobile) NET`；
  三星 `ro.csc.*=CHN/CN/CHC`。全量属性扫描无美区残留。
- 旧的「模拟器内部只有 311740」问题已由 EF_AD MNC 长度修正解决：SIM 正常注册后
  `dumpsys telephony.registry` 的 `CellIdentity` / `rRplmn` 与 `isub` 的 MCC/MNC 都正确；
  守护循环只负责在飞行模式/信号事件回退时补救。

## 注意 / 已知问题

- **运营商注册**：modem simulator 仍自带 `311740 Android Virtual Operator` 等默认项，但 SIM 的 IMSI 前缀
  与 EF_AD MNC 长度正确后（46000 为 2 位 MNC、310260 为 3 位），modem 会按 SIM 运营商注册，
  `dumpsys` 中 `rRplmn` / `CellIdentity`/ `isub` 均为 profile 的值；`service.sh` 仍会覆盖并守护 `gsm.*` 属性，
  防止飞行模式或信号切换时回退。
- **deviceId 唯一性**：XHS 的 `deviceId`（如 `98369556-…`）来自设备级存储（keystore 派生），克隆后可能所有机一样；
  需要严格唯一可以再清 `/data/misc/keystore/persistent.sqlite`（未在脚本里做，风险自负）。
- **改 SIM 配置必须在模拟器停止时**（见上方前置条件）。
- **快照**：默认 `-no-snapshot`，避免 quickboot 快照带上旧属性/旧 build prop。
- **多开资源**：每台默认 2G RAM / 4 核；多开建议 `--ram 1536M --cores 2`。
- **locale**：模块在 zygote 启动前由 `post-fs-data.sh` 写入 `persist.sys.locale` 与 `ro.product.locale*`，
  首次开机即生效；`service.sh` 还会同步 `settings system_locales`，不要再只靠 `setprop` 等重启。
- **时区**：模拟器会默认按宿主机时区自动校准，模块已把 `settings global auto_time_zone` 置 0，
  因此美区机在中国主机上也会保持 `America/Los_Angeles`。
- **区域字段硬编码**：当前 `cn_xhs` / `us_tiktok` 的映射写在模块脚本的 `case` 里（profile.env 的
  `LOCALE/TZ` 供 `start_avd.sh` 首次 provision 使用）；新增 profile 需同时改两个脚本，见上文。
- **IMEI** 依赖当前 Android 15 模板里 `/vendor/lib64/libril-modem-lib.so` 的 8 条指令字签名；系统库一变，
  `post-fs-data.sh` 会检测失败并保持原厂值（`867400022047199`），需要按新反汇编更新偏移。
- **NFC** 只有特性/属性伪装，没有 NfcService/HAL，`NfcAdapter` 为 null；部分 App/GMS 可能打印 warning 日志。
- **GPS** 仅在模拟器层注入（`emu geo fix`），不是真实 GNSS；每次启动以 `profile.env` 为准。
- **蓝牙 MAC** 只改 controller 地址（guest 蓝牙服务读取的值），底层仍走 emulator 的 netsim 模拟射频。
- 模拟器 `-prop` 只接受 `qemu.*` 开头且实测没落到属性；用 `-append-userspace-opt androidboot.qemu.profile=` 才稳。

## 环境变量覆盖

| 变量 | 默认 |
|---|---|
| `ANDROID_SDK_ROOT` | `~/Library/Android/sdk` |
| `ANDROID_AVD_HOME` | `~/.android/avd` |
| `TEMPLATE` | `rooted_xhs` |
| `RAMDISK` | `~/rooted_xhs_magisk_ramdisk.img` |

## 母版 AVD 模板下载

`instagram-console`（设备工作台）首次“新建 Android 虚拟机”时会自动下载母版：

- GitHub 单资产上限 2 GiB，母版拆成两片（应用会自动下载、合并并校验完整 sha256）：
  - https://github.com/cwjgege/xhs-avd-kit/releases/download/template-v5/rooted_xhs_template.tar.001
    - 1500000000 bytes，sha256 `d72881a9f1b4670b72d6740b128847ef6ea06674595c977dcd5d38cc982c77e8`
  - https://github.com/cwjgege/xhs-avd-kit/releases/download/template-v5/rooted_xhs_template.tar.002
    - 1265002240 bytes，sha256 `8477260b222767fe15de24decdc189570a9a6718d08609000e7f0e02d6039b7f`
- 合并后：2765002240 bytes，sha256 `59af5682fd0a9f1d2e43196e59aea03f20af43106fd59cf2400b6a20fcfa3e8e`
- 手动合并：`cat rooted_xhs_template.tar.001 rooted_xhs_template.tar.002 > rooted_xhs_template.tar`
- 解压到 `<data>/avd/template/`（含 `rooted_xhs.avd`、`ramdisk.img`、`profiles/`、`sim/`）
- 本版模板包含模块 v1.8（在 v1.6 区域伪装 + 自动时区关闭的基础上，同步 v1.7 的 qemu 属性清理、固定家用 Wi-Fi SSID、RIL/传感器/EGL 伪装，并新增 USB 特性 XML）、新 SIM 模板（CN EF_AD 2 位 MNC / 美区 ICCID 89012602 / 美区 +1 号码 / FPLMN / CN ICCID 89860012）以及更新后的 profiles。

### Android 14 母版（Redmi K40S 专用）

普通机型继续使用上面的 Android 15 `template-v5` 母版；`redmi_k40s` 使用独立的真 Android 14（API 34）Google Play 母版（带 Play 商店 / GMS）：

- 发布：`template-v8-a14`（解压到 `<data>/avd/template-a14/`，目录结构与 A15 母版相同；内置 xhs_disguise v1.12、p2net 1.1.0、dbg_ramdisk_hider v1.1、usb_debug_hider v1.2，并附带 `kernel-ranchu-k40s.gz` 4.19 内核）
  - https://github.com/cwjgege/xhs-avd-kit/releases/download/template-v8-a14/rooted_xhs_a14_template.tar.000
    - 1000000000 bytes，sha256 `6911b5a9a15bd198ca467d36ec764b09c2f63dd71dae657d0e75afe21b140d3e`
  - https://github.com/cwjgege/xhs-avd-kit/releases/download/template-v8-a14/rooted_xhs_a14_template.tar.001
    - 1000000000 bytes，sha256 `c5cb4d1fa2daa6634abf78b9d2f29257f9cd483fbf59fadc868f8a11f161f485`
  - https://github.com/cwjgege/xhs-avd-kit/releases/download/template-v8-a14/rooted_xhs_a14_template.tar.002
    - 1000000000 bytes，sha256 `701be88abd3df1669a136a2ca281ee2919fd2e940477d8bbab1e41516e27c24f`
  - https://github.com/cwjgege/xhs-avd-kit/releases/download/template-v8-a14/rooted_xhs_a14_template.tar.003
    - 959999488 bytes，sha256 `d9f90442e6e8b99c94b957a5a63f5a13a81e473c48d4bec9edc7030d6a6e0cf2`
- 合并后：3959999488 bytes，sha256 `136d0e9b0d8034c5d6be9aecb378890a84435c4241f82936a872ca5be552430d`
- 旧版回滚：`template-v7-a14`（内置 v1.11，4 卷，合并 sha256 `1b16a146adc78c59ac2f80a40d320ab258aafb2c521b3da3f378586944f49dd9`）仍保留在 releases。
- 系统镜像：`system-images;android-34;google_apis_playstore;arm64-v8a`（r14，zip 1548905381 bytes，sha256 `8359fc54b9c91465b8cbc74816e581d143d63deeeded445a2761738b74ea6f67`）。旧的 `google_apis` A14 镜像（`image34`）仍保留在包清单里，已有 K40S 克隆继续用自己的 system image 启动（ramdisk 仍取 `template-a14/ramdisk.img`）。
- 制作要点：
  - Play 镜像是 `user` build：`ro.debuggable=0`，`adb root` 不可用（root 走 Magisk `su`）；Magisk 环境沿用旧 A14 母版（Magisk 31.1 / Zygisk Next 1.5.3 / Zygisk Assistant，denylist `com.google.android.gms` / `gsf` / `vending`，policy `2000|2|0|1|1`），Magisk 补丁 ramdisk 由 Play 镜像的官方 ramdisk 经 `magiskboot` 修补重打包。
  - 模板内模块为最新 `xhs_disguise` v1.11（含 `devices/redmi_k40s.prop` 与本仓库最新 `post-fs-data.sh` / `service.sh`）。
  - 模块 v1.11 去模拟器痕迹（envcheck 24 → 5，仅剩 `/debug_ramdisk`、宿主 gfxstream 给出的 GL renderer/version/`ANDROID_EMU_*` 扩展 3 项、USB 调试）：
    - `vendor-files/patch_vendor_libs.py` 等长替换 EGL/GLES/Vulkan/encoder/allocator/camera/codec2/sensors/mapper/qemu-props 里的 `emulation`/`ranchu`/`goldfish`/`ANDROID_EMU_` 字串；mapper 实现库改名为 `android.hardware.graphics.mapper@3.0-impl-adreno.so` 并单独 `chcon same_process_hal_file`（libui 回退加载仍能匹配 `-impl*.so`，应用 maps 不再出现 ranchu）。
    - `post-fs-data.sh` 在 zygote 前把 `/dev/goldfish_pipe_dprctd|sync|address_space` 改名为 `/dev/.gpipe_dprctd|.gsync|.gaddr`（库内路径同步补丁、保 inode/fd），并 bind 伪造 `/proc/cpuinfo`（Cortex-A55/A76、implementer 0x41、非 Apple）。
    - `/vendor/bin` 整目录 overlay 保留 `qemu-props`（换成打过 `.gpipe_dprctd` 路径补丁的副本）/`init.ranchu-core.sh`/`init.ranchu-net.sh`，供开机阶段初始化 modem/蓝牙/GNSS 属性与 mac80211_hwsim 网卡；`service.sh` 等 `sys.boot_completed` 后再从 overlay 删除这些脚本，并把 `/dev/vport* /dev/hvc*` 改名、修正 `/dev/bluetooth0 -> /dev/.vport8p2`（保已打开的 fd）。
    - `service.sh` 停 `goldfish-logcat` 并清属性、`cmd overlay disable` 两个 `EmulationPixel7` 资源 overlay（消除 maps 里的 `emulation` APK 路径）、tmpfs 覆盖 `/sys/bus/platform/drivers`、电池调为 86% 放电；5 个 profile 的 `ro.bootloader=unknown` 改为可信值。
    - 模板 userdata 已预关闭两个 overlay，开机即生效。
  - 模块 v1.10 的 32 位 ABI 属性（`ro.product/system/vendor.product.cpu.abilist32`）由 `post-fs-data.sh` 跳过、`service.sh` 等 `sys.boot_completed=1` 后 5 秒再补设（设备 id 由 `post-fs-data.sh` 写到 `$MODDIR/.device`，因为末尾会删掉 `ro.boot.qemu.device`）：
    - 提前到 `apexd.status=ready` 设会踩 init.rc 的 `on property:apexd.status=ready && property:ro.product.cpu.abilist32=*` → `exec_start boringssl_self_test_apex32`：64 位 only 的 Play 镜像没有 32 位运行时，也没有 `boringssl_self_test32` → `reboot_on_failure reboot,boringssl-self-check-failed` 重启循环 → Magisk 进 Safe mode。
    - 但设得太早（开机中）也不行：`ro.zygote=zygote64` 没有 zygote_secondary，system_server `finishBooting` → `ZygoteProcess.bootCompleted()` 看到 abilist32 非空就去连 zygote_secondary → `ZygoteStartFailedEx: Error connecting to zygote` 反复崩。等 boot_completed 之后再设，`am get-config` 里 `abi: arm64-v8a,armeabi-v7a,armeabi` 正常，system_server 稳定。
  - Wi-Fi：连之前先 `cmd wifi force-country-code enabled <cn|us>` 按 profile 预置国家码，守护循环里的 `get-country-code` 比较改成大写（`cmd wifi get-country-code` 返回 `Wifi Country Code = US`）；否则连上 5 秒后国家码变化触发 `Regulatory domain changed to country: 00` → 断开且不再重连。关机后首连可能被 ConnectivityService 当 lingering 网络清掉（`handleLingerComplete`，之后 `CMD_START_CONNECT but no requests ... bailing`），`service.sh` 8 秒后还没连上会切一次飞行模式（on 4s → off → 8s）再连一轮，实测可验证通过并接管默认网络（`Active default network` 变成 WIFI 的 netId，不再停在 Ethernet/蜂窝）。
  - 模块 v1.10 起不再写 `persist.graphics.egl=emulation`：EGL 改为把完整 `/vendor/lib64/egl`（及 `hw`）目录（`cp -a` 原目录 + `vendor-files/` 的 adreno 库）放到 `/data/local/tmp/.ig_*` 再 bind 回原路径，并 `restorecon -R` 恢复 `same_process_hal_file` 标签（不再 `chcon vendor_file`，否则 surfaceflinger 读不了 libEGL_*.so 崩溃）。Zygisk Assistant 只卸载源在 `/data/adb` / Magisk tmpfs 的挂载，`/data/local/tmp` 的绑定在 DenyList 应用里依然可见。
  - 模板内模块 v1.8 新增 `android.hardware.usb.host` / `usb.accessory` 特性 XML：伪装把 `ro.boot.qemu` 置 0 后 SystemServer 不再按 `isEmulator` 启动 UsbService，而 A14 模拟器镜像本身也没声明 USB 特性 → `dumpsys usb` 报 `Can't find service: usb`，UsbManager 为 null，设置首页（TopLevelBatteryPreferenceController）NPE 闪退；补齐后 `dumpsys usb` 正常、设置首页可正常打开。
  - 模板内模块 v1.7 强化模拟器痕迹清理：删除 `ro.boot.qemu` / `ro.kernel.qemu` / `init.svc.qemu-*` / `ro.boot.desk_avd` 等属性；`gsm.version.ril-impl` 运行时纠正为 `Qualcomm RIL 1.0`；K40S 使用 `ro.hardware.egl/gralloc=adreno` 及 `lib*_adreno.so` / `gralloc.adreno.so` 副本；传感器 HAL 改名 `Qualcomm*`；Wi-Fi 使用固定家用 SSID `Xiaomi_5G_8A2C`（WPA2，由 emulator `-netsim-args` 提供，控制台与模块一致）。
  - `redmi_k40s.prop` 将 `ro.board.api_level` / `ro.board.first_api_level` 设为 `31`（真机为 30）：AOSP A14 会把 <=30 当作 legacy HIDL 指纹设备，与模拟器的 AIDL 指纹 HAL 重复注册导致 system_server 崩溃（`BiometricServiceRegistry`）。
  - 档案不写 `ro.frp.pst`（否则 `PersistentDataBlockService` checksum 失败崩溃），并显式写 `ro.debuggable=0` / `ro.adb.secure=1` 遮蔽 A14 镜像的 userdebug 特征。
  - `ro.miui.region=CN` 保留档案值（`post-fs-data.sh` 优先保留真机档案指定值，不再被 profile 地区覆盖）；non-A/B 模拟器清掉 `ro.boot.slot_suffix` / `ro.boot.updated_parts`，避免 update_verifier 反复重启。
