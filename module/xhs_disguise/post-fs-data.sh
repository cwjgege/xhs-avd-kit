#!/system/bin/sh
# Magisk post-fs-data: 用 resetprop 改写属性
# 机型档案由宿主机通过 -append-userspace-opt androidboot.qemu.device=<id> 传入，
# 无参数时回退 Pixel 7（兼容旧模板行为）。
R=/debug_ramdisk/resetprop
[ -x "$R" ] || R=/data/adb/magisk/resetprop

rp() { $R -n "$1" "$2"; }
del() { $R --delete "$1" 2>/dev/null; }

MODDIR="${0%/*}"
[ -d "$MODDIR/devices" ] || MODDIR=/data/adb/modules/xhs_disguise

DEVICE="$(getprop ro.boot.qemu.device)"
case "$DEVICE" in
  ''|*[!a-z0-9_]*) DEVICE=pixel7 ;;
esac
PROP="$MODDIR/devices/$DEVICE.prop"
if [ ! -f "$PROP" ]; then
  DEVICE=pixel7
  PROP="$MODDIR/devices/pixel7.prop"
fi

field() { sed -n "s/^$1=//p" "$PROP" | head -n 1; }

MODEL="$(field ro.product.model)"
BRAND="$(field ro.product.brand)"
MANU="$(field ro.product.manufacturer)"
DEV="$(field ro.product.device)"
NAME="$(field ro.product.name)"
BOARD="$(field ro.product.board)"
FP="$(field ro.build.fingerprint)"
BID="$(field ro.build.id)"
INC="$(field ro.build.version.incremental)"
BDATE="$(field ro.build.date)"
BDATE_UTC="$(field ro.build.date.utc)"
SEC="$(field ro.build.version.security_patch)"
FLAVOR="$(field ro.build.flavor)"
DISP="$(field ro.build.display.id)"
DESC="$(field ro.build.description)"
HOST="$(field ro.build.host)"
FIRSTAPI="$(field ro.product.first_api_level)"
VULKAN="$(field ro.hardware.vulkan)"

# 机型核心属性
rp ro.product.model "$MODEL"
rp ro.product.brand "$BRAND"
rp ro.product.manufacturer "$MANU"
rp ro.product.device "$DEV"
rp ro.product.name "$NAME"
rp ro.product.board "$BOARD"
rp ro.product.first_api_level "$FIRSTAPI"
for p in vendor system product system_ext odm odm_dlkm vendor_dlkm bootimage system_dlkm; do
  rp ro.product.$p.model "$MODEL"
  rp ro.product.$p.brand "$BRAND"
  rp ro.product.$p.manufacturer "$MANU"
  rp ro.product.$p.device "$DEV"
  rp ro.product.$p.name "$NAME"
done

# 指纹 / 版本（各分区先用同一套，档案文件里的逐分区覆盖在后面生效）
for p in vendor system product system_ext odm bootimage system_dlkm vendor_dlkm; do
  rp ro.$p.build.fingerprint "$FP"
  rp ro.$p.build.id "$BID"
  rp ro.$p.build.version.incremental "$INC"
  rp ro.$p.build.tags release-keys
  rp ro.$p.build.type user
  rp ro.$p.build.date "$BDATE"
  rp ro.$p.build.date.utc "$BDATE_UTC"
done
rp ro.build.fingerprint "$FP"
rp ro.bootimage.build.fingerprint "$FP"
rp ro.build.id "$BID"
rp ro.build.version.incremental "$INC"
rp ro.build.description "$DESC"
rp ro.build.flavor "$FLAVOR"
rp ro.build.display.id "$DISP"
rp ro.build.product "$DEV"
rp ro.build.tags release-keys
rp ro.build.type user
rp ro.build.date "$BDATE"
rp ro.build.date.utc "$BDATE_UTC"
rp ro.build.host "$HOST"
rp ro.build.version.security_patch "$SEC"
rp ro.vendor.build.security_patch "$SEC"

# SoC / 硬件名 / qemu 特征
rp ro.kernel.qemu 0
rp ro.boot.qemu 0
rp ro.hardware "$DEV"
rp ro.boot.hardware "$DEV"
rp ro.hardware.vulkan "$VULKAN"
del ro.hardware.power

# 删除残留的 ro.boot.qemu.* 标记（保留 adb.pubkey 以免影响 adb 授权）
for k in \
  ro.boot.qemu.skin \
  ro.boot.qemu.vsync \
  ro.boot.qemu.camera_hq_edge_processing \
  ro.boot.qemu.camera_protocol_ver \
  ro.boot.qemu.cpuvulkan.version \
  ro.boot.qemu.gltransport.drawFlushInterval \
  ro.boot.qemu.gltransport.name \
  ro.boot.qemu.hwcodec.avcdec \
  ro.boot.qemu.hwcodec.hevcdec \
  ro.boot.qemu.hwcodec.vpxdec \
  ro.boot.qemu.settings.system.screen_off_timeout; do
  del "$k"
done
# 保留 emulator 给的 ro.boot.qemu.avd_name（工作台据此绑定 scrcpy 实时流）

# Build.* 残留的模拟器特征 & 通用 AVB / 调试指纹
rp ro.build.characteristics "$(field ro.build.characteristics)"
rp ro.boot.verifiedbootstate green
rp ro.boot.flash.locked 1
rp ro.boot.warranty_bit 0
rp ro.warranty_bit 0
rp ro.boot.avb_version 1.3
rp ro.boot.hardware.gltransport ""
del persist.adb.wifi.guid
rp ro.product.cpu.pagesize.max 4096
rp dalvik.vm.isa.arm64.variant cortex-a55
rp ro.build.ab_update true
rp ro.boot.boot_devices 14700000.ufs
rp ro.boot.vbmeta.device_state locked

# 清理旧版固定 Pixel 7 专属键（档案文件会按需重新写入）
del ro.boot.hardware.sku
del ro.boot.product.hardware.sku
del ro.boot.hardware.revision
del ro.boot.hardware.color
del ro.boot.hardware.coo

# 应用档案文件的逐项属性（后写覆盖前面：逐分区 fingerprint、bootloader、
# SKU、soc、baseband 等设备专属值都以档案为准）
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    ''|\#*) continue ;;
  esac
  k="${line%%=*}"
  v="${line#*=}"
  rp "$k" "$v"
done < "$PROP"

# ---- 网络指纹：按 serialno 派生每台克隆唯一的 MAC / hostname ----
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
rp net.hostname "android-${B}"
MODEL="$(getprop ro.product.model)"
BT_SUFFIX="$(printf '%s' "${B#${B%????}}" | tr 'a-f' 'A-F')"
rp bluetooth.device.default_name "${MODEL:-Android}-${BT_SUFFIX}"

# ---- 隐藏 /system/xbin/su（emulator 镜像里的 su 会露馅）----
umount /system/xbin 2>/dev/null
mount -t tmpfs tmpfs /system/xbin

# 设备选择标记已在上面读取并应用，删除避免留 qemu 痕迹
del ro.boot.qemu.device
