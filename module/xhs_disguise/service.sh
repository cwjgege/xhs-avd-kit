#!/system/bin/sh
# 启动完成后再删 qemu/goldfish 属性（init 启动服务时会重新写入这些 init.svc.*）
R=/debug_ramdisk/resetprop
[ -x "$R" ] || R=/data/adb/magisk/resetprop
until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 1; done
sleep 5
for p in vendor.qemu.sf.fake_camera qemu.sf.lcd_density ro.boot.qemu.avd_name \
         ro.boot.qemu.adb.pubkey ro.boot.logcat ro.boot.debug.hwui.renderer \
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

# ---- region / carrier profile -------------------------------------------
# 由宿主机 start_avd.sh 通过 -append-userspace-opt androidboot.qemu.profile=<id> 传入（即 ro.boot.qemu.profile）
PROFILE="$(getprop ro.boot.qemu.profile)"
[ -z "$PROFILE" ] && PROFILE="$(getprop qemu.profile)"
[ -z "$PROFILE" ] && PROFILE="$(getprop profile)"
[ -z "$PROFILE" ] && PROFILE="$(getprop ro.boot.profile)"
case "$PROFILE" in
  cn_xhs)
    P_MCC=460; P_MNC=00; P_ISO=cn; P_ALPHA="中国移动"; P_TZ="Asia/Shanghai" ;;
  us_tiktok)
    P_MCC=310; P_MNC=260; P_ISO=us; P_ALPHA="T-Mobile"; P_TZ="America/Los_Angeles" ;;
esac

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

  apply_profile
  i=0
  while [ $i -lt 6 ]; do
    sleep 2
    [ "$(getprop gsm.operator.numeric)" = "$NUM" ] && break
    apply_profile
    i=$((i + 1))
  done
  [ -n "${P_TZ:-}" ] && $R -n persist.sys.timezone "$P_TZ" 2>/dev/null

  # 守护：telephony 在飞行模式 / 信号变化后会把 gsm.* 刷回模拟器默认(311740)，这里定期纠正
  while true; do
    sleep 20
    if [ "$(getprop gsm.operator.numeric)" != "$NUM" ] || \
       [ "$(getprop gsm.sim.operator.numeric)" != "$NUM" ] || \
       [ "$(getprop gsm.operator.alpha)" != "$P_ALPHA" ]; then
      apply_profile
    fi
  done
fi
