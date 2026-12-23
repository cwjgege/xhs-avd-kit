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
for p in vendor.qemu.sf.fake_camera qemu.sf.lcd_density \
         ro.boot.qemu.adb.pubkey ro.boot.qemu.virtiowifi ro.boot.logcat ro.boot.debug.hwui.renderer \
         ro.boot.dalvik.vm.heapsize ro.boot.opengles.version \
         vendor.qemu.vport.bluetooth vendor.qemu.vport.modem; do
  $R -d "$p" 2>/dev/null
done
$R -d init.svc.qemu-props 2>/dev/null
$R -d init.svc.qemu-device-state 2>/dev/null
$R -d init.svc.qemu-props-bootcomplete 2>/dev/null
$R -d init.svc.ranchu-adb-setup 2>/dev/null
$R -d init.svc.ranchu-net 2>/dev/null
$R -d init.svc.ranchu-setup 2>/dev/null
$R -d init.svc.goldfish-logcat 2>/dev/null
$R -d init.svc.android-hardware-media-c2-goldfish-hal-1-0 2>/dev/null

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
         com.android.emulator.radio.config; do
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
      case "$WIFI_CC" in
        *"= $P_COUNTRY"*) ;;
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
      case "$WIFI_CC" in
        *"= $P_COUNTRY"*) ;;
        *) cmd wifi force-country-code enabled "$P_COUNTRY" >/dev/null 2>&1 ;;
      esac
    fi
    if [ -n "$BASEBAND" ] && [ "$(getprop gsm.version.baseband)" != "$BASEBAND" ]; then
      $R -n gsm.version.baseband "$BASEBAND" 2>/dev/null
      $R -n gsm.version.baseband1 "$BASEBAND" 2>/dev/null
    fi
    ensure_adid
  done
fi
