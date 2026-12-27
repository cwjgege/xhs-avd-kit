#!/system/bin/sh
# Magisk post-fs-data: 用 resetprop 改写属性
# 机型档案由宿主机通过 -append-userspace-opt androidboot.qemu.device=<id> 传入，
# 无参数时回退 Pixel 7（兼容旧模板行为）。
R=/debug_ramdisk/resetprop
[ -x "$R" ] || R=/data/adb/magisk/resetprop

rp() { $R -n "$1" "$2"; }
del() { $R --delete "$1" 2>/dev/null; }
delp() { $R -p --delete "$1" 2>/dev/null; }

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
# 供 service.sh 使用（post-fs-data 末尾会删掉 ro.boot.qemu.device）
printf '%s\n' "$DEVICE" > "$MODDIR/.device" 2>/dev/null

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
# ro.boot.hardware.vulkan is set by the emulator to "adreno"; Pixel 9 is Mali.
rp ro.boot.hardware.vulkan "$VULKAN"
del ro.hardware.power
del ro.boot.debug.sf.nobootanimation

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
# 删除 qemu/工作台自定义名称；控制台改用 ro.boot.serialno 绑定实时流
del ro.boot.qemu.avd_name
del ro.boot.desk_avd

# Build.* 残留的模拟器特征 & 通用 AVB / 调试指纹
rp ro.build.characteristics "$(field ro.build.characteristics)"
rp ro.bootmode normal
rp ro.boot.verifiedbootstate green
rp ro.boot.flash.locked 1
rp ro.boot.warranty_bit 0
rp ro.warranty_bit 0
rp ro.boot.avb_version 1.3
del ro.boot.hardware.gltransport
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
  # 64 位 Play 镜像没有 32 位运行时，也没有 32 位 boringssl 自检二进制：
  # abilist32 必须等 apexd.status=ready 事件过去后再设（见 service.sh），这里先跳过。
  case "$k" in
    *.cpu.abilist32) continue ;;
  esac
  rp "$k" "$v"
done < "$PROP"

# 模拟器底层为 non-A/B：若档案带入真机的 slot_suffix，会让 update_verifier 去查找
# bootctrl HAL（emulator 没有），触发反复重启并把 Magisk 顶进 Safe mode，这里清掉。
del ro.boot.slot_suffix
del ro.boot.updated_parts

# ---- 区域 / 语言 / 时区 / 运营商（按 profile 在 zygote 启动前写入，首启即生效）----
# 美区 profile 会把设备里可被软件识别的区域信号全部切成美国，中国区同理切成中国。
PROFILE="$(getprop ro.boot.qemu.profile)"
case "$PROFILE" in
  cn_xhs)
    R_MCC=460; R_MNC=00; R_ISO=cn; R_ALPHA="中国移动"
    R_LOCALE=zh-CN; R_LANG=zh; R_COUNTRY=CN; R_TZ=Asia/Shanghai ;;
  us_tiktok)
    R_MCC=310; R_MNC=260; R_ISO=us; R_ALPHA="T-Mobile"
    R_LOCALE=en-US; R_LANG=en; R_COUNTRY=US; R_TZ=America/Los_Angeles ;;
esac
# 美区出口 IP 的时区由宿主机写到模块目录；无文件时使用 profile 默认值（洛杉矶）
if [ "$PROFILE" = us_tiktok ] && [ -s "$MODDIR/timezone" ]; then
  R_TZ="$(cat "$MODDIR/timezone")"
fi
if [ -n "${R_MCC:-}" ]; then
  R_NUM="$R_MCC$R_MNC"
  rp persist.sys.locale "$R_LOCALE"
  rp persist.sys.language "$R_LANG"
  rp persist.sys.country "$R_COUNTRY"
  rp ro.product.locale "$R_LOCALE"
  rp ro.product.locale.language "$R_LANG"
  rp ro.product.locale.region "$R_COUNTRY"
  rp persist.sys.timezone "$R_TZ"
  rp persist.sys.wifi.country_code "$R_COUNTRY"
  rp gsm.sim.operator.numeric "$R_NUM"
  rp gsm.sim.operator.alpha "$R_ALPHA"
  rp gsm.sim.operator.iso-country "$R_ISO"
  rp gsm.operator.numeric "$R_NUM"
  rp gsm.operator.alpha "$R_ALPHA"
  rp gsm.operator.iso-country "$R_ISO"
  rp debug.tracing.mcc "$R_MCC"
  rp debug.tracing.mnc "$R_MNC"
  MIUI_REGION="$(field ro.miui.region)"
  case "$BRAND" in
    google)
      rp ro.boot.hardware.coo "$R_COUNTRY" ;;
    Xiaomi|Redmi|POCO)
      # 真机档案若明确指定 ro.miui.region（如 K40S 中国版为 CN），优先保留；
      # 否则沿用按地区切换的逻辑（Global/CN）。
      if [ -n "$MIUI_REGION" ]; then rp ro.miui.region "$MIUI_REGION"
      elif [ "$R_COUNTRY" = CN ]; then rp ro.miui.region CN
      else rp ro.miui.region Global; fi ;;
    samsung)
      if [ "$R_COUNTRY" = CN ]; then
        rp ro.csc.country_code CHN; rp ro.csc.countryiso_code CN; rp ro.csc.sales_code CHC
      else
        rp ro.csc.country_code USA; rp ro.csc.countryiso_code US; rp ro.csc.sales_code XAA
      fi ;;
  esac
fi

# 记录机型 baseband，service.sh 在框架/RIL 启动后会再纠正一次（gsm.version.baseband 会被写回 1.0.0.0）
BASEBAND="$(field gsm.version.baseband)"
[ -n "$BASEBAND" ] && printf '%s\n' "$BASEBAND" > "$MODDIR/.baseband"
RIL_IMPL="$(field gsm.version.ril-impl)"
[ -n "$RIL_IMPL" ] && printf '%s\n' "$RIL_IMPL" > "$MODDIR/.rilimpl"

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

# ---- NFC：模拟器无 NFC 控制器，仅做属性/特性伪装（feature XML 由模块 system/ 覆盖）----
rp ro.hardware.nfc_nci nxp

# ---- 隐藏 /system/xbin/su（emulator 镜像里的 su 会露馅）----
umount /system/xbin 2>/dev/null
mount -t tmpfs tmpfs /system/xbin

# ---- 清理旧版 K40S 使用的 persist.graphics.egl=emulation ----
# 真机没有这个属性；现在改为把完整 EGL 目录 bind 到 /vendor/lib64/egl，
# 让 DenyList 应用也能看到 libEGL_adreno.so（Zygisk Assistant 只卸载源在
# /data/adb 或 Magisk tmpfs 的挂载，/data/local/tmp 源会保留）。
delp persist.graphics.egl
del persist.graphics.egl

mount_vendor_spoof() {
  local src="$1" data="$2"; shift 2
  [ -d "$src" ] || return 0
  local tag dst tmp f
  tag="$(printf '%s' "${src#/}" | tr '/' '_')"
  dst="/data/local/tmp/.ig_$tag"; tmp="$dst.new"
  rm -rf "$tmp"
  mkdir -p "$tmp" || return 0
  cp -a "$src/." "$tmp/" 2>/dev/null || { rm -rf "$tmp"; return 0; }
  [ -n "$data" ] && cp -a "$MODDIR/vendor-files/$data/." "$tmp/" 2>/dev/null
  [ "$data" = bin ] && chmod 755 "$tmp/hw/"* "$tmp/qemu-props" 2>/dev/null
  # Vulkan 驱动按 ro.hardware.vulkan=adreno 查找 vulkan.adreno.so
  if [ "$data" = hw ] && [ -f "$tmp/vulkan.ranchu.so" ]; then
    cp -f "$tmp/vulkan.ranchu.so" "$tmp/vulkan.adreno.so" 2>/dev/null
  fi
  # 删除模拟器命名的残留（emulation / ranchu / qemu-props / fstab ...）
  for f in "$@"; do rm -rf "$tmp/$f"; done
  chmod 755 "$tmp" 2>/dev/null
  rm -rf "$dst" 2>/dev/null
  mv "$tmp" "$dst" 2>/dev/null || return 0
  mount --bind "$dst" "$src" 2>/dev/null
  # /data 挂的是 nosuid，bind 挂载会继承 nosuid；nosuid 挂载上 exec 会禁用
  # SELinux 域转换（avc: denied nosuid_transition / execute_no_trans），init 无法
  # 启动 /vendor/bin/hw 下的 HAL，必须欠掉 nosuid。
  mount -o remount,suid "$src" 2>/dev/null
  # 按目标路径恢复 SELinux 标签：/vendor/lib64/egl(/.*)? 必须是
  # same_process_hal_file，标成 vendor_file 会让 surfaceflinger 读不了
  # libEGL_*.so 而崩溃（"couldn't find an OpenGL ES implementation"）。
  restorecon -R "$src" 2>/dev/null
  # 改名的 mapper 实现库不在 vendor_file_contexts 里，显式打上 same_process_hal_file
  if [ "$data" = hw ]; then
    chcon u:object_r:same_process_hal_file:s0 \
      "$src/android.hardware.graphics.mapper@3.0-impl-adreno.so" 2>/dev/null
  fi
}
mkdir -p /data/local/tmp
# egl/hw：叠加 adreno 库并删掉 libEGL_emulation.so / vulkan.ranchu.so 等残留
mount_vendor_spoof /vendor/lib64/egl egl \
  libEGL_emulation.so libGLESv1_CM_emulation.so libGLESv2_emulation.so \
  libEGL_angle.so libGLESv1_CM_angle.so libGLESv2_angle.so
mount_vendor_spoof /vendor/lib64/hw hw vulkan.ranchu.so gralloc.default.so \
  android.hardware.graphics.mapper@3.0-impl-ranchu.so
# /vendor/bin：qemu-props / init.ranchu*.sh 启动阶段还要用，先保留（qemu-props 用打过
# .gpipe_dprctd 补丁的副本）；service.sh 启动完成后再从 overlay 里删掉。
# /vendor/etc：删掉 fstab.ranchu / init.ranchu.rc（init 已在挂载前解析完 rc）。
mount_vendor_spoof /vendor/bin bin
mount_vendor_spoof /vendor/etc "" fstab.ranchu init/hw/init.ranchu.rc

# ---- /vendor/lib64 单个库覆盖：设备节点改名后的路径 + 去掉 ANDROID_EMU_* 扩展 ----
for f in "$MODDIR"/vendor-files/lib64/*.so; do
  [ -f "$f" ] || continue
  n="${f##*/}"
  dst="/data/local/tmp/.ig_lib64_$n"
  cp -f "$f" "$dst" 2>/dev/null || continue
  chmod 644 "$dst" 2>/dev/null
  mount --bind "$dst" "/vendor/lib64/$n" 2>/dev/null
  mount -o remount,suid "/vendor/lib64/$n" 2>/dev/null
  restorecon "/vendor/lib64/$n" 2>/dev/null
done

# ---- /proc/cpuinfo：模拟器内核报 Apple M 系列（implementer 0x61 / part 0x000）-
# 改成普通 ARM Cortex 大小核（big.LITTLE）。核数沿用内核报告的核数。
spoof_cpuinfo() {
  local dst=/data/local/tmp/.ig_cpuinfo n i
  n=$(grep -c '^processor' /proc/cpuinfo 2>/dev/null)
  case "$n" in ''|*[!0-9]*) n=8 ;; esac
  [ "$n" -ge 1 ] || n=8
  {
    i=0
    while [ "$i" -lt "$n" ]; do
      printf 'processor\t: %d\n' "$i"
      printf 'BogoMIPS\t: 49.15\n'
      printf 'Features\t: fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics fphp asimdhp cpuid asimdrdm lrcpc dcpop asimddp\n'
      printf 'CPU implementer\t: 0x41\n'
      printf 'CPU architecture: 8\n'
      if [ "$i" -ge $((n / 2)) ]; then
        printf 'CPU variant\t: 0x4\n'
        printf 'CPU part\t: 0xd41\n'
      else
        printf 'CPU variant\t: 0x1\n'
        printf 'CPU part\t: 0xd05\n'
      fi
      printf 'CPU revision\t: 0\n\n'
      i=$((i + 1))
    done
  } > "$dst" 2>/dev/null
  [ -s "$dst" ] && mount --bind "$dst" /proc/cpuinfo 2>/dev/null
}
spoof_cpuinfo

# ---- 隐藏 emulator 内核设备节点：改名而不是删除（保留 inode）----
# goldfish_* 必须在 zygote/surfaceflinger 启动前改名：修补后的 GL 库已把路径改成
# /dev/.gXXX，否则 eglInitialize 会报 "failed to connect to opengles pipe"。
# vport*/hvc* 留给 service.sh：RIL/蓝牙/GNSS 开机时按 vendor.qemu.vport.* 属性打开
# /dev/vport8p*，/dev/bluetooth0 也由 init 在该属性出现时链到原路径。
for pair in goldfish_pipe_dprctd:.gpipe_dprctd goldfish_sync:.gsync goldfish_address_space:.gaddr; do
  d="${pair%%:*}"; h="${pair#*:}"
  [ -e "/dev/$d" ] && mv "/dev/$d" "/dev/$h" 2>/dev/null
done


# ---- 每台克隆唯一的 IMEI（按 serialno 派生，补丁 RIL 库内嵌的立即数常量）----
# libril-modem-lib.so 的 RefRadioModem::getImei 把 15 位 IMEI 编成了 8 条立即数指令，
# 这里把库复制一份、改写这 8 条指令为 serial 派生的 IMEI（带 Luhn 校验）再 bind 覆盖。
IMEI="$(awk -v serial="$(getprop ro.serialno)" 'BEGIN{
  s=tolower(serial); d="35";
  for(i=3;i<=length(s)&&length(d)<14;i++){
    idx=index("0123456789abcdef",substr(s,i,1))-1;
    if(idx>=0) d=d (idx%10);
  }
  if(length(d)!=14) exit;
  sum=0;
  for(i=1;i<=14;i++){ v=substr(d,i,1)+0; if(i%2==1){ v*=2; if(v>9)v-=9 } sum+=v }
  print d ((10-sum%10)%10);
}')"
read4() { od -An -tu1 -j "$2" -N 4 "$1" 2>/dev/null | { read a b c d; echo $((a+b*256+c*65536+d*16777216)); }; }
write4() {
  local v=$1 off=$2 file=$3
  local b0=$((v&255)) b1=$(((v>>8)&255)) b2=$(((v>>16)&255)) b3=$(((v>>24)&255))
  printf "\\$(printf '%03o' $b0)\\$(printf '%03o' $b1)\\$(printf '%03o' $b2)\\$(printf '%03o' $b3)" |
    dd of="$file" bs=1 seek="$off" conv=notrunc 2>/dev/null
}
patch_ril_imei() {
  local src=/vendor/lib64/libril-modem-lib.so dst=/data/adb/modules/xhs_disguise/libril-modem-lib.patched.so
  [ -f "$src" ] && [ -n "$IMEI" ] || return 0
  cp "$src" "$dst" 2>/dev/null || return 0
  local offs="0x3d5a4 0x3d5a8 0x3d5b8 0x3d5bc 0x3d60c 0x3d610 0x3d618 0x3d620"
  local olds="0x5286c708 0x72a686e8 0x52860688 0x72a60608 0xd2864648 0xf2a68608 0xf2c626e8 0xf2e72728"
  local off expect
  # 指令签名不匹配（系统库版本变了）就放弃，避免改坏 RIL
  set -- $olds
  for off in $offs; do
    expect=$1; shift
    [ "$(read4 "$dst" "$((off))")" = "$((expect))" ] || { rm -f "$dst"; return 0; }
  done
  # 15 位 IMEI → 8 个 16 位立即数字符对
  local imms
  imms="$(awk -v s="$IMEI" 'BEGIN{
    for(i=1;i<=15;i++) c[i]=substr(s,i,1)+48;
    printf "%d %d %d %d %d %d %d %d\n", c[1]+c[2]*256, c[3]+c[4]*256, c[4]+c[5]*256, c[6]+c[7]*256,
      c[8]+c[9]*256, c[10]+c[11]*256, c[12]+c[13]*256, c[14]+c[15]*256;
  }')"
  local imm old
  set -- $imms
  for off in $offs; do
    imm=$1; shift
    old=$(read4 "$dst" "$((off))")
    write4 $(( (old & ~(65535<<5)) | ((imm & 65535)<<5) )) "$((off))" "$dst" || { rm -f "$dst"; return 0; }
  done
  chcon u:object_r:vendor_file:s0 "$dst" 2>/dev/null
  mount --bind "$dst" "$src" 2>/dev/null
}
patch_ril_imei

# 设备选择标记已在上面读取并应用，删除避免留 qemu 痕迹
del ro.boot.qemu.device
