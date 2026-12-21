#!/system/bin/sh
# Magisk post-fs-data: 用 resetprop 改写属性
R=/debug_ramdisk/resetprop
[ -x "$R" ] || R=/data/adb/magisk/resetprop

rp() { $R -n "$1" "$2"; }

# 机型
rp ro.product.model "Pixel 7"
rp ro.product.brand google
rp ro.product.manufacturer Google
rp ro.product.device panther
rp ro.product.name panther
for p in vendor system product system_ext odm odm_dlkm vendor_dlkm; do
  rp ro.product.$p.model "Pixel 7"
  rp ro.product.$p.brand google
  rp ro.product.$p.manufacturer Google
  rp ro.product.$p.device panther
  rp ro.product.$p.name panther
done

# 指纹 / 版本
FP="google/panther/panther:15/AP4A.250105.002/12843315:user/release-keys"
for p in vendor system product system_ext odm; do
  rp ro.$p.build.fingerprint "$FP"
  rp ro.$p.build.tags release-keys
  rp ro.$p.build.type user
  rp ro.$p.build.id AP4A.250105.002
  rp ro.$p.build.version.incremental 12843315
done
rp ro.build.fingerprint "$FP"
rp ro.build.tags release-keys
rp ro.build.type user
rp ro.build.id AP4A.250105.002
rp ro.build.version.incremental 12843315
rp ro.build.description "panther-user 15 AP4A.250105.002 12843315 release-keys"

# SoC 与 API 级别
rp ro.soc.model "Google Tensor G2"
rp ro.soc.manufacturer Google
rp ro.product.first_api_level 33

# 硬件名 / qemu 特征
rp ro.kernel.qemu 0
rp ro.boot.qemu 1
rp ro.hardware panther
rp ro.boot.hardware panther
$R --delete ro.hardware.power
rp ro.hardware.vulkan mali

# 删除残留的 ro.boot.qemu.* 标记（保留 adb.pubkey 以免影响 adb 授权）
for k in \
  ro.boot.qemu.skin \
  ro.boot.qemu.vsync \
  ro.boot.qemu.virtiowifi \
  ro.boot.qemu.camera_hq_edge_processing \
  ro.boot.qemu.camera_protocol_ver \
  ro.boot.qemu.cpuvulkan.version \
  ro.boot.qemu.gltransport.drawFlushInterval \
  ro.boot.qemu.gltransport.name \
  ro.boot.qemu.hwcodec.avcdec \
  ro.boot.qemu.hwcodec.hevcdec \
  ro.boot.qemu.hwcodec.vpxdec \
  ro.boot.qemu.settings.system.screen_off_timeout; do
  $R --delete "$k"
done
# 保留 emulator 给的 ro.boot.qemu.avd_name（工作台据此绑定 scrcpy 实时流）

# Build.* 残留的模拟器特征
rp ro.product.board panther
rp ro.build.product panther
rp ro.build.flavor panther-user
rp ro.build.characteristics nosdcard
rp ro.build.display.id AP4A.250105.002
rp ro.bootimage.build.fingerprint "$FP"
rp ro.boot.verifiedbootstate green
rp ro.boot.flash.locked 1
rp ro.boot.warranty_bit 0
rp ro.warranty_bit 0
rp ro.bootloader "cloudripper-15.2-12878710"
rp ro.boot.hardware.platform gs201
rp ro.boot.hardware.sku GVU6C
rp ro.boot.product.hardware.sku GVU6C
rp ro.boot.hardware.revision MP1.0
rp ro.boot.hardware.color BLK
rp ro.boot.hardware.coo CN
rp ro.boot.avb_version 1.3
rp ro.boot.hardware.gltransport ""
$R --delete persist.adb.wifi.guid

# 更多 Pixel 7 一致性
rp ro.boot.qemu 0
rp ro.board.platform gs201
rp gsm.version.baseband "g5300g-000000-230610-B-1111111"
rp ro.build.date.utc 1736035200
rp ro.build.date "Sun Jan  5 00:00:00 UTC 2025"

# ---- 追加：dlkm/bootimage 命名与 build 一致性 ----
for p in bootimage system_dlkm vendor_dlkm; do
  rp ro.product.$p.brand google
  rp ro.product.$p.manufacturer Google
  rp ro.product.$p.device panther
  rp ro.product.$p.name panther
  rp ro.product.$p.model "Pixel 7"
done
for p in bootimage system_dlkm vendor_dlkm; do
  rp ro.$p.build.fingerprint "$FP"
  rp ro.$p.build.id AP4A.250105.002
  rp ro.$p.build.version.incremental 12843315
  rp ro.$p.build.date "Sun Jan  5 00:00:00 UTC 2025"
  rp ro.$p.build.date.utc 1736035200
  rp ro.$p.build.tags release-keys
  rp ro.$p.build.type user
done
for p in odm product system system_ext vendor; do
  rp ro.$p.build.date "Sun Jan  5 00:00:00 UTC 2025"
  rp ro.$p.build.date.utc 1736035200
done
rp ro.build.host abfarm-release-rbe-32-00011
rp ro.build.version.security_patch 2025-01-05
rp ro.vendor.build.security_patch 2025-01-05
rp ro.product.cpu.pagesize.max 4096

# ---- 隐藏 /system/xbin/su（emulator 镜像里的 su 会露馅）----
umount /system/xbin 2>/dev/null
mount -t tmpfs tmpfs /system/xbin

# ---- 追加：Build 一致性与 qemu 残留清理（2026-12-17）----
rp dalvik.vm.isa.arm64.variant cortex-a55
rp ro.build.ab_update true
rp ro.boot.boot_devices 14700000.ufs
rp ro.boot.vbmeta.device_state locked
