#!/system/bin/sh

MODDIR="${0%/*}"
[ -d "$MODDIR/devices" ] || MODDIR=/data/adb/modules/xhs_disguise

# ---- 网络指纹：按 serialno 派生每台克隆唯一的 MAC / hostname（尽早执行）----
SER="$(getprop ro.serialno)"
HEX="$(printf '%s' "$SER" | tr -d -c '0-9A-Fa-f' | tr 'A-F' 'a-f')"
if [ ${#HEX} -ge 12 ]; then
  B="${HEX#${HEX%????????????}}"
else
  B="000000000000"
fi
M0="${B%??????????}"; B1="${B#??}"
M1="${B1%????????}"; B2="${B1#??}"
M2="${B2%??????}"; B3="${B2#??}"
M3="${B3%????}"; B4="${B3#??}"
M4="${B4%??}"; M5="${B4#??}"
MAC_ETH="02:$M0:$M1:$M2:$M3:$M4"
MAC_WLAN="06:$M0:$M1:$M2:$M3:$M4"
for i in eth0 wlan0; do
  [ -e "/sys/class/net/$i" ] || continue
  case "$i" in
    wlan0) M="$MAC_WLAN" ;;
    *) M="$MAC_ETH" ;;
  esac
  /system/bin/ip link set dev "$i" address "$M" 2>/dev/null
done
# 启动完成后再删 qemu/goldfish 属性（init 启动服务时会重新写入这些 init.svc.*）
R=/debug_ramdisk/resetprop
[ -x "$R" ] || R=/data/adb/magisk/resetprop
# 读取宿主机的 region/carrier profile 后立刻删除该 qemu 标记（工作台只依赖 avd_name）
PROFILE="$(getprop ro.boot.qemu.profile)"
[ -z "$PROFILE" ] && PROFILE="$(getprop qemu.profile)"
[ -z "$PROFILE" ] && PROFILE="$(getprop profile)"
[ -z "$PROFILE" ] && PROFILE="$(getprop ro.boot.profile)"
$R -d ro.boot.qemu.profile 2>/dev/null
$R -d ro.boot.qemu.avd_name 2>/dev/null

until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 1; done
sleep 5

# ---- 清掉模拟器残留：
# init.ranchu.rc 在 post-fs-data 挂载前已被 init 解析，goldfish-logcat 服务仍会
# 写已被隐藏的 /dev/hvc1（退出码 1 → 5s 重启循环并污染属性）；另外关闭默认启用的
# EmulationPixel7 资源 overlay（其 APK 路径 /product/overlay/EmulationPixel7/...
# 会出现在每个应用的 /proc/self/maps，带 "emulation" 字样）。
setprop ctl.stop goldfish-logcat >/dev/null 2>&1
cmd overlay disable --user 0 com.android.internal.emulation.pixel_7 >/dev/null 2>&1
cmd overlay disable --user 0 com.android.systemui.emulation.pixel_7 >/dev/null 2>&1
# OMS 的 onUnlockedUser 可能晚于 sys.boot_completed，解锁后会按旧状态重载；
# 延迟多次重试，确保 user 0 的 overlay 状态最终落盘为禁用。
nohup sh -c 'sleep 12; cmd overlay disable --user 0 com.android.internal.emulation.pixel_7 >/dev/null 2>&1; cmd overlay disable --user 0 com.android.systemui.emulation.pixel_7 >/dev/null 2>&1; sleep 12; cmd overlay disable --user 0 com.android.internal.emulation.pixel_7 >/dev/null 2>&1; cmd overlay disable --user 0 com.android.systemui.emulation.pixel_7 >/dev/null 2>&1' >/dev/null 2>&1 &
sleep 1
for k in init.svc.goldfish-logcat init.svc_debug_pid.goldfish-logcat \
         sys.init.updatable_crashing_process_name sys.init.updatable_crashing; do
  $R -d "$k" 2>/dev/null
done

# ---- 隐藏 emulator 内核设备节点：改名而不是删除（保留 inode，已打开的 fd 继续可用）----
# 库里的路径字符串已由 patch_vendor_libs.py 同步改成 .gXXX；/dev/bluetooth0 指向
# vport8p2，改名后同步改链；/proc/cpuinfo 由 post-fs-data 的 bind 覆盖。
for pair in goldfish_pipe_dprctd:.gpipe_dprctd goldfish_sync:.gsync goldfish_address_space:.gaddr; do
  d="${pair%%:*}"; h="${pair#*:}"
  [ -e "/dev/$d" ] && mv "/dev/$d" "/dev/$h" 2>/dev/null
done
for d in /dev/vport*; do
  [ -e "$d" ] || continue
  mv "$d" "/dev/.${d##*/}" 2>/dev/null
done
[ -L /dev/bluetooth0 ] && ln -sfn /dev/.vport8p2 /dev/bluetooth0 2>/dev/null
for d in /dev/hvc*; do
  [ -e "$d" ] || continue
  mv "$d" "/dev/.${d##*/}" 2>/dev/null
done
# /sys/bus/platform/drivers/goldfish_pipe 无法删除，用空 tmpfs 盖住整个 drivers 目录
mount -t tmpfs tmpfs /sys/bus/platform/drivers 2>/dev/null

# ---- 电池：模拟器默认 100% 且插着 AC（envcheck 判为默认模拟器）；改成放电中的 86% ----
dumpsys battery set level 86 >/dev/null 2>&1
dumpsys battery set status 3 >/dev/null 2>&1
dumpsys battery set ac 0 >/dev/null 2>&1
dumpsys battery set usb 0 >/dev/null 2>&1
dumpsys battery set wireless 0 >/dev/null 2>&1

# ---- 32 位 ABI 属性：必须等 boot 完成（finishBooting 结束）之后再设 ----------
# 64 位 only 的 Play 镜像（system-images;android-34;google_apis_playstore;arm64-v8a）
# 没有 32 位运行时（没有 32 位 boringssl 自检二进制，也没有 zygote_secondary）：
#  - 若 post-fs-data 就设 ro.product.cpu.abilist32，init 在 apexd.status=ready 时
#    exec_start boringssl_self_test_apex32（二进制不存在 → reboot_on_failure
#    reboot,boringssl-self-check-failed → 重启循环 → Magisk Safe mode）；
#  - 若在 system_server finishBooting 之前设，AMS 的 ZygoteProcess.bootCompleted()
#    会去连 zygote_secondary socket（镜像里没有 → system_server 每轮崩溃重启）。
# 所以 post-fs-data 先跳过这三条，等 sys.boot_completed=1 之后再补上。
DEVICE="$(cat "$MODDIR/.device" 2>/dev/null)"
[ -n "$DEVICE" ] || DEVICE="$(getprop ro.boot.qemu.device)"
case "$DEVICE" in ''|*[!a-z0-9_]*) DEVICE=pixel7 ;; esac
PROP="$MODDIR/devices/$DEVICE.prop"
[ -f "$PROP" ] || PROP="$MODDIR/devices/pixel7.prop"
if grep -q '^ro.product.cpu.abilist32=' "$PROP" 2>/dev/null; then
  for k in ro.product.cpu.abilist32 ro.system.product.cpu.abilist32 ro.vendor.product.cpu.abilist32; do
    v="$(sed -n "s/^$k=//p" "$PROP" | head -n 1)"
    [ -n "$v" ] && $R -n "$k" "$v" 2>/dev/null
  done
fi
for p in vendor.qemu.sf.fake_camera qemu.sf.lcd_density \
         ro.boot.qemu.adb.pubkey ro.boot.qemu.virtiowifi ro.boot.logcat ro.boot.debug.hwui.renderer \
         ro.boot.dalvik.vm.heapsize ro.boot.opengles.version \
         vendor.qemu.vport.bluetooth vendor.qemu.vport.modem vendor.qemu.vport.gnss; do
  $R -d "$p" 2>/dev/null
done
# 启动阶段的 oneshot 服务跑完后再从 /vendor/bin overlay 里隐藏这些程序/脚本：
# qemu-props 在 on boot 运行（经补丁后的 .gpipe_dprctd 拿 vendor.qemu.vport.* 等属性）；
# init.ranchu-net.sh 在 post-fs-data 建 mac80211_hwsim 网卡（Wi-Fi 必需）；
# init.ranchu-core.sh 在 dev.bootcomplete 运行；qemu-export-property 导出 adb key/device_state。
w=0
while [ "$(getprop init.svc.qemu-props-bootcomplete)" = running ] && [ $w -lt 8 ]; do
  sleep 1; w=$((w + 1))
done
for f in qemu-props qemu-export-property init.ranchu-core.sh init.ranchu-net.sh; do
  rm -f "/vendor/bin/$f" 2>/dev/null
done
$R -d init.svc.qemu-props 2>/dev/null
$R -d init.svc.qemu-device-state 2>/dev/null
$R -d init.svc.qemu-props-bootcomplete 2>/dev/null
$R -d init.svc.ranchu-adb-setup 2>/dev/null
$R -d init.svc.ranchu-net 2>/dev/null
$R -d init.svc.ranchu-setup 2>/dev/null
$R -d init.svc.goldfish-logcat 2>/dev/null
$R -d init.svc.android-hardware-media-c2-goldfish-hal-1-0 2>/dev/null
# qemu 标记彻底删除（真机不存在这些属性）；包括 init/属性服务残留的调试键
for p in ro.boot.qemu ro.kernel.qemu qemu.hw.mainkeys vendor.qemu.dev.bootcomplete \
         init.svc.qemu-adb-keys init.svc.qemu-adb-setup \
         init.svc_debug_pid.qemu-adb-keys init.svc_debug_pid.qemu-adb-setup \
         init.svc_debug_pid.qemu-device-state init.svc_debug_pid.qemu-props \
         init.svc_debug_pid.qemu-props-bootcomplete \
         ro.boottime.qemu-adb-keys ro.boottime.qemu-adb-setup ro.boottime.qemu-device-state \
         ro.boottime.qemu-props ro.boottime.qemu-props-bootcomplete; do
  $R -d "$p" 2>/dev/null
done

# ---- 设备名称：Settings 默认 sdk_gphone64_arm64 是明显模拟器痕迹 ----
MODEL="$(getprop ro.product.model)"
if [ -n "$MODEL" ]; then
  [ "$(settings get global device_name 2>/dev/null)" = "$MODEL" ] || settings put global device_name "$MODEL" 2>/dev/null
  [ "$(settings get secure bluetooth_name 2>/dev/null)" = "$MODEL" ] || settings put secure bluetooth_name "$MODEL" 2>/dev/null
fi

# ---- 隐藏模拟器专用包：风险 SDK 枚举应用时不应看到 emulator/goldfish/ranchu ----
PKGS="$(pm list packages 2>/dev/null)"
for p in com.android.emulator.multidisplay com.google.android.networkstack.tethering.emulator \
         com.android.internal.ranchu.commonoverlay com.google.android.connectivity.resources.goldfish.overlay \
         com.android.emulator.radio.config com.google.android.googlesdksetup; do
  case "$PKGS" in
    *"package:$p"*) pm uninstall --user 0 "$p" >/dev/null 2>&1 ;;
  esac
done

# ---- 广告 ID：默认是 null；按 serial 派生稳定且每台唯一的 UUID 并允许跟踪 ----
ensure_adid() {
  H="$(printf '%s' "adid:$(getprop ro.serialno)" | sha256sum | cut -c1-32)"
  [ ${#H} -eq 32 ] || return
  AD_ID="${H:0:8}-${H:8:4}-4${H:13:3}-8${H:17:3}-${H:20:12}"
  [ "$(settings get secure advertising_id 2>/dev/null)" = "$AD_ID" ] || \
    settings put secure advertising_id "$AD_ID" 2>/dev/null
  case "$(settings get secure limit_ad_tracking 2>/dev/null)" in
    0|1) ;;
    *) settings put secure limit_ad_tracking 0 2>/dev/null ;;
  esac
}
ensure_adid

# ---- 固定家用 Wi-Fi SSID / WPA2 口令：与宿主机 -netsim-args 一致 ----
# netsimd 由同宿主上的模拟器共享，AP 由第一个启动的实例决定；若按克隆派生 SSID，
# 多开时后启动的克隆会连不上。固定成普通家用 AP 名称，既消除 AndroidWifi 痕迹
# 也保证任意并发实例都能连接。
WIFI_SSID="Xiaomi_5G_8A2C"
WIFI_PSK="munch2026home"
# Wi-Fi 国家码必须在连 Wi-Fi 之前设好：连上后再 force-country-code，wificond 会
# 重置接口把刚建立的连接断开；断开后蜂窝顶替默认网络、Wi-Fi 的 NetworkRequest 被
# 满足，再 connect-network 会 "CMD_START_CONNECT but no requests ... bailing" 连不回来。
case "$PROFILE" in
  cn_xhs) WIFI_CC_WANT=cn ;;
  us_tiktok) WIFI_CC_WANT=us ;;
esac
if [ -n "${WIFI_CC_WANT:-}" ]; then
  WIFI_CC="$(cmd wifi get-country-code 2>/dev/null)"
  case "$WIFI_CC" in
    *"= $(printf '%s' "$WIFI_CC_WANT" | tr 'a-z' 'A-Z')"*) ;;
    *) cmd wifi force-country-code enabled "$WIFI_CC_WANT" >/dev/null 2>&1 ;;
  esac
fi
wifi_connected() {
  case "$(cmd wifi status 2>/dev/null)" in
    *"Wifi is connected to \"$WIFI_SSID\""*) return 0 ;;
  esac
  return 1
}
connect_wifi() {
  i=0
  while [ $i -lt 8 ]; do
    wifi_connected && return 0
    cmd wifi connect-network "$WIFI_SSID" wpa2 "$WIFI_PSK" >/dev/null 2>&1
    i=$((i + 1))
    sleep 1
  done
  wifi_connected
}
connect_wifi
sleep 8
# 刚连上时 ConnectivityService 可能把 Wi-Fi 当 lingering 网络清掉（默认网络已被
# Ethernet/蜂窝占着，NetworkMonitor 验证（~5s）还没完就 handleLingerComplete 断开；
# 断开后 Wi-Fi 请求被满足，再 connect-network 会报 "CMD_START_CONNECT but no requests
# ... bailing" 连不回来）。实测切一次飞行模式再连，验证能通过并接管默认网络，
# 所以这里 8 秒后还没连上就 toggle 一次飞行模式重来。
if ! wifi_connected; then
  cmd connectivity airplane-mode enable >/dev/null 2>&1
  sleep 4
  cmd connectivity airplane-mode disable >/dev/null 2>&1
  sleep 8
  connect_wifi
fi

# ---- Root 隐藏：目标应用与 GMS 加入 Magisk DenyList，交给 Zygisk Assistant ----
MAGISK=magisk
[ -x /debug_ramdisk/magisk ] && MAGISK=/debug_ramdisk/magisk
for p in com.instagram.android com.zhiliaoapp.musically com.instagram.barcelona \
         com.xingin.xhs com.ss.android.ugc.aweme com.google.android.gms com.google.android.gsf com.android.vending; do
  pm path "$p" >/dev/null 2>&1 || continue
  "$MAGISK" --denylist add "$p" >/dev/null 2>&1
done

# ---- baseband：post-fs-data 设过，但框架/RIL 启动后会写回 1.0.0.0，这里再纠正 ----
BASEBAND="$(cat "$MODDIR/.baseband" 2>/dev/null)"
if [ -n "$BASEBAND" ]; then
  $R -n gsm.version.baseband "$BASEBAND" 2>/dev/null
  $R -n gsm.version.baseband1 "$BASEBAND" 2>/dev/null
fi
# RIL 实现串同理，RIL 启动后会写回 android reference-ril 1.0
RIL_IMPL="$(cat "$MODDIR/.rilimpl" 2>/dev/null)"
if [ -n "$RIL_IMPL" ] && [ "$(getprop gsm.version.ril-impl)" != "$RIL_IMPL" ]; then
  $R -n gsm.version.ril-impl "$RIL_IMPL" 2>/dev/null
fi

# ---- 每台克隆唯一的 hostname（post-fs-data 里已设过一次，这里防止 init/网络服务覆盖）----
SER="$(getprop ro.serialno)"
HEX="$(printf '%s' "$SER" | tr -d -c '0-9A-Fa-f' | tr 'A-F' 'a-f')"
if [ ${#HEX} -ge 12 ]; then
  B="${HEX#${HEX%????????????}}"
else
  B="000000000000"
fi
$R -n net.hostname "android-${B}" 2>/dev/null

# ---- region / carrier / locale profile ----------------------------------
# 由宿主机通过 -append-userspace-opt androidboot.qemu.profile=<id> 传入（即 ro.boot.qemu.profile）
case "$PROFILE" in
  cn_xhs)
    P_MCC=460; P_MNC=00; P_ISO=cn; P_ALPHA="中国移动"
    P_LOCALE=zh-CN; P_LANG=zh; P_COUNTRY=CN; P_TZ="Asia/Shanghai"; P_TIME_12_24=24 ;;
  us_tiktok)
    P_MCC=310; P_MNC=260; P_ISO=us; P_ALPHA="T-Mobile"
    P_LOCALE=en-US; P_LANG=en; P_COUNTRY=US; P_TZ="America/Los_Angeles"; P_TIME_12_24=12 ;;
esac

TZ_FILE="$MODDIR/timezone"
if [ "$PROFILE" = us_tiktok ] && [ -s "$TZ_FILE" ]; then P_TZ="$(cat "$TZ_FILE")"; fi
if [ -n "${P_MCC:-}" ]; then
  NUM="$P_MCC$P_MNC"
  apply_profile() {
    $R -n gsm.sim.operator.numeric "$NUM" 2>/dev/null
    $R -n gsm.sim.operator.alpha "$P_ALPHA" 2>/dev/null
    $R -n gsm.sim.operator.iso-country "$P_ISO" 2>/dev/null
    $R -n gsm.operator.numeric "$NUM" 2>/dev/null
    $R -n gsm.operator.alpha "$P_ALPHA" 2>/dev/null
    $R -n gsm.operator.iso-country "$P_ISO" 2>/dev/null
    $R -n debug.tracing.mcc "$P_MCC" 2>/dev/null
    $R -n debug.tracing.mnc "$P_MNC" 2>/dev/null
  }
  apply_region() {
    [ "$(getprop persist.sys.locale)" = "$P_LOCALE" ] || $R -n persist.sys.locale "$P_LOCALE" 2>/dev/null
    [ "$(getprop persist.sys.language)" = "$P_LANG" ] || $R -n persist.sys.language "$P_LANG" 2>/dev/null
    [ "$(getprop persist.sys.country)" = "$P_COUNTRY" ] || $R -n persist.sys.country "$P_COUNTRY" 2>/dev/null
    [ "$(getprop ro.product.locale)" = "$P_LOCALE" ] || $R -n ro.product.locale "$P_LOCALE" 2>/dev/null
    [ "$(getprop ro.product.locale.language)" = "$P_LANG" ] || $R -n ro.product.locale.language "$P_LANG" 2>/dev/null
    [ "$(getprop ro.product.locale.region)" = "$P_COUNTRY" ] || $R -n ro.product.locale.region "$P_COUNTRY" 2>/dev/null
    [ "$(getprop persist.sys.timezone)" = "$P_TZ" ] || $R -n persist.sys.timezone "$P_TZ" 2>/dev/null
    [ "$(getprop persist.sys.wifi.country_code)" = "$P_COUNTRY" ] || $R -n persist.sys.wifi.country_code "$P_COUNTRY" 2>/dev/null
    # 应用与框架读取的系统语言 / 时间格式设置
    [ "$(settings get system system_locales 2>/dev/null)" = "$P_LOCALE" ] || settings put system system_locales "$P_LOCALE" 2>/dev/null
    [ "$(settings get system time_12_24 2>/dev/null)" = "$P_TIME_12_24" ] || settings put system time_12_24 "$P_TIME_12_24" 2>/dev/null
    # 禁止模拟器按宿主机自动校时区（否则宿主机在 +8 时美区会漂回 Asia/Shanghai）
    [ "$(settings get global auto_time_zone 2>/dev/null)" = "0" ] || settings put global auto_time_zone 0 2>/dev/null
    [ "$(settings get global wifi_country_code 2>/dev/null)" = "$P_COUNTRY" ] || settings put global wifi_country_code "$P_COUNTRY" 2>/dev/null
    # Wi-Fi 国家码通常跟随 SIM/小区 MCC；这里再用 root 覆盖兜底
    WIFI_CC="$(cmd wifi get-country-code 2>/dev/null)"
    if [ -n "$WIFI_CC" ]; then
      # get-country-code 输出是大写（"= US"），P_COUNTRY 是小写（"us"）
      case "$WIFI_CC" in
        *"= $(printf '%s' "$P_COUNTRY" | tr 'a-z' 'A-Z')"*) ;;
        *) cmd wifi force-country-code enabled "$P_COUNTRY" >/dev/null 2>&1 ;;
      esac
    fi
  }

  apply_profile
  apply_region
  i=0
  while [ $i -lt 6 ]; do
    sleep 2
    [ "$(getprop gsm.operator.numeric)" = "$NUM" ] && break
    apply_profile
    i=$((i + 1))
  done

  # 守护：telephony 在飞行模式 / 信号变化后会把 gsm.* 刷回模拟器默认，这里定期纠正；
  # 同时守住 locale / timezone / Wi-Fi 国家码等区域信号。
  while true; do
    sleep 20
    if [ "$PROFILE" = us_tiktok ] && [ -s "$TZ_FILE" ]; then P_TZ="$(cat "$TZ_FILE")"; fi
    if [ "$(getprop gsm.operator.numeric)" != "$NUM" ] || \
       [ "$(getprop gsm.sim.operator.numeric)" != "$NUM" ] || \
       [ "$(getprop gsm.operator.alpha)" != "$P_ALPHA" ] || \
       [ "$(getprop gsm.operator.iso-country)" != "$P_ISO" ]; then
      apply_profile
    fi
    if [ "$(getprop persist.sys.locale)" != "$P_LOCALE" ] || \
       [ "$(getprop persist.sys.timezone)" != "$P_TZ" ] || \
       [ "$(getprop persist.sys.wifi.country_code)" != "$P_COUNTRY" ]; then
      apply_region
    fi
    WIFI_CC="$(cmd wifi get-country-code 2>/dev/null)"
    if [ -n "$WIFI_CC" ]; then
      # get-country-code 输出是大写（"= US"），P_COUNTRY 是小写（"us"）
      case "$WIFI_CC" in
        *"= $(printf '%s' "$P_COUNTRY" | tr 'a-z' 'A-Z')"*) ;;
        *) cmd wifi force-country-code enabled "$P_COUNTRY" >/dev/null 2>&1 ;;
      esac
    fi
    if [ -n "$BASEBAND" ] && [ "$(getprop gsm.version.baseband)" != "$BASEBAND" ]; then
      $R -n gsm.version.baseband "$BASEBAND" 2>/dev/null
      $R -n gsm.version.baseband1 "$BASEBAND" 2>/dev/null
    fi
    if [ -n "$RIL_IMPL" ] && [ "$(getprop gsm.version.ril-impl)" != "$RIL_IMPL" ]; then
      $R -n gsm.version.ril-impl "$RIL_IMPL" 2>/dev/null
    fi
    ensure_adid
  done
fi
