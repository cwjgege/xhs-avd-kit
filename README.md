# xhs-avd-kit

macOS 上批量创建「已 root / 可伪装多种机型 / 可切换 SIM 运营商」Android 模拟器（AVD）的小工具集。

核心思路：**母版 AVD 克隆 + profile**。母版里已经装好 Magisk / Zygisk Next / Zygisk Assistant / `xhs_disguise` 模块
（9 套 Android 15 机型档案 + 隐藏 qemu 痕迹 + 每台唯一 MAC/hostname/蓝牙名）；`create_avd.sh` 克隆母版并按 profile 生成 SIM（随机 IMSI/ICCID）；
`start_avd.sh` 启动时把 profile id 通过 `androidboot.qemu.profile` 传给 guest，模块 `service.sh` 在开机后把
`gsm.*` / 时区等属性设成对应地区并持续守护。

## 目录结构

```
create_avd.sh            从母版克隆新 AVD（支持 --profile / --device / --ram / --cores）
start_avd.sh             启动 AVD（自动带 profile/device 参数），首次启动自动 provision
profiles/
  cn_xhs.env             中国区（中国移动 460/00, zh-CN, Asia/Shanghai）
  us_tiktok.env          美区（T-Mobile 310/260, en-US, America/Los_Angeles）
sim/
  cn_mobile.icc.xml      SIM 卡 ICC 配置（IMSI 前缀 46000，EF_AD 声明 MNC 2 位）
  tmobile_us.icc.xml     SIM 卡 ICC 配置（IMSI 前缀 310260）
  numeric_operator.xml   运营商 numeric → 名称表
module/xhs_disguise/     母版里 /data/adb/modules/xhs_disguise 的源文件
  module.prop
  devices/*.prop         9 套 Android 15 机型档案（Pixel 7/8/9、小米 14、Redmi Note 13 Pro 5G、
                         三星 Galaxy S24/S23、索尼 Xperia 1 V/1 VI）
  post-fs-data.sh        按 androidboot.qemu.device 应用机型档案 + qemu 清理
  service.sh             boot 后 qemu 清理 + 按 profile 设置 gsm.*/timezone + 按 serial 生成 MAC/hostname/蓝牙名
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
# 可选机型：pixel7 pixel8 pixel9 xiaomi14 redmi_note13_pro galaxy_s24 galaxy_s23 xperia_1_v xperia_1_vi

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
```

`create_avd.sh` 每次克隆会重新随机生成 SIM 的 IMSI（保留 MCC+MNC 前缀）与 ICCID（保留前 8 位并重算
Luhn 校验位），并把创建时选定的机型写入 `profile.env` 的 `DEVICE_ID`（创建后不可改）。

新增地区：复制一个 `.env` → 准备 `sim/<SIM_ID>.icc.xml`（改 `<CIMI>` 的 IMSI；MNC 为 2 位时还要把
EF_AD 的 `144,0,00000003` 改成 `144,0,01000003` 声明 MNC 长度 2）→
在 `sim/numeric_operator.xml` 加一条 → 在 `module/xhs_disguise/service.sh` 的 `case "$PROFILE"` 里加一条
（设 `P_MCC/P_MNC/P_ISO/P_ALPHA/P_TZ`）。

## 工作原理

1. **create_avd.sh**
   - `cp -c -R` 克隆 `~/.android/avd/<template>.avd`（APFS 写时复制，秒级）
   - 重写 `<name>.ini`、清理 `hardware-qemu.ini` / 快照 / 锁文件（避免带上母版瞬时状态）
   - 覆盖 `modem_simulator/iccprofile_for_sim0.xml`（SIM/IMSI）和 `numeric_operator.xml`
   - 写 `<name>.avd/profile.env` + 随机 `SERIAL=`（避免克隆机 serial 相同）
2. **start_avd.sh**
   - `emulator -avd <name> -port <port> ...`，并追加
     `-append-userspace-opt androidboot.qemu.profile=<PROFILE_ID>`（guest 里是 `ro.boot.qemu.profile`）
   - 模块 `service.sh` 等 `sys.boot_completed` 后 `resetprop` 一组 `gsm.*`（operator/sim operator 的
     numeric、alpha、iso-country、`debug.tracing.mcc/mnc`）和 `persist.sys.timezone`
   - **守护循环**：telephony 在飞行模式/信号事件后会把 `gsm.*` 刷回模拟器默认值（`311740` /
     `Android Virtual Operator`），service.sh 每 20 秒检查一次并重新写回 profile 的值
   - 首次启动（没有 `.provisioned`）还会：`settings put secure android_id <random>`、
     `setprop persist.sys.locale`（重启后生效）、`pm clear com.xingin.xhs`
3. 因为 profile 参数每次启动都带，**重启后配置不变**。

## 已验证 (2026-12)

- `cn_xhs` 克隆机（t_cn）启动后：
  `gsm.operator.numeric=46000`、`gsm.operator.alpha=中国移动`、`gsm.operator.iso-country=cn`、
  `gsm.sim.operator.numeric=46000`、`debug.tracing.mcc=460`、`mnc=00`。
- 飞行模式 on/off 后，`gsm.sim.operator.numeric` 保持 46000（来自修好的 ICC/EF_AD）；
  `gsm.operator.*` 被守护循环纠正回 46000 / 中国移动。
- 冷启动（杀 emulator 再 `start_avd.sh`）后以上值依旧生效。

## 注意 / 已知问题

- **网络运营商是 emulator 写死的**：qemu 里 modem simulator 的运营商列表固定为
  `311740 Android Virtual Operator` / `310300` / `310400`，所以 telephony 内部 `ServiceState`
  （`TelephonyManager.getNetworkOperator()`）仍是 311740；只能靠 resetprop 覆盖 `gsm.operator.*` 系统属性。
  `gsm.sim.operator.*` 走 SIM IMSI，已经是正确的 46000 / 中国移动。
- **deviceId 唯一性**：XHS 的 `deviceId`（如 `98369556-…`）来自设备级存储（keystore 派生），克隆后可能所有机一样；
  需要严格唯一可以再清 `/data/misc/keystore/persistent.sqlite`（未在脚本里做，风险自负）。
- **改 SIM 配置必须在模拟器停止时**（见上方前置条件）。
- **快照**：默认 `-no-snapshot`，避免 quickboot 快照带上旧属性/旧 build prop。
- **多开资源**：每台默认 2G RAM / 4 核；多开建议 `--ram 1536M --cores 2`。
- **locale**：`setprop persist.sys.locale` 只在下次重启生效（首次 provision 会提示）。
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
  - https://github.com/cwjgege/xhs-avd-kit/releases/download/template-v2/rooted_xhs_template.tar.001
    - 1500000000 bytes，sha256 `082de04e107f73283abdc58dcd71e7300edc5bcb5f8d4274545083a030fd61cd`
  - https://github.com/cwjgege/xhs-avd-kit/releases/download/template-v2/rooted_xhs_template.tar.002
    - 930172672 bytes，sha256 `b6a3c8ea069b676dd6e78325a1e7c36e6c2fd2339949dab75c27b188fd4f9d7d`
- 合并后：2430172672 bytes，sha256 `d45f9bd1656968ad63d9ecf2b6df5dacb72622e7086f5c029f987bbf7ab52795`
- 手动合并：`cat rooted_xhs_template.tar.001 rooted_xhs_template.tar.002 > rooted_xhs_template.tar`
- 解压到 `<data>/avd/template/`（含 `rooted_xhs.avd`、`ramdisk.img`、`profiles/`、`sim/`）
