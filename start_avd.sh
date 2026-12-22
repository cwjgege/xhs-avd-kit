#!/usr/bin/env bash
# 启动 create_avd.sh 建出来的 AVD：自动带 profile 参数，首次启动自动 provision
#
# 用法:
#   ./start_avd.sh <name> [--port 5554] [--headless] [--foreground] [--no-provision] [-- <emulator 额外参数>]
#
# 说明:
#   - 默认后台启动（日志在 <avd>.avd/emulator.log），并等待开机 + 首次 provision
#   - --foreground 直接前台运行 emulator（Ctrl+C 退出）
#   - provision（首次）：随机 android_id、时区、清 XHS 数据、校验运营商属性
set -euo pipefail

SDK="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
EMU="$SDK/emulator/emulator"
ADB="$SDK/platform-tools/adb"
AVD_HOME="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
RAMDISK="${RAMDISK:-$HOME/rooted_xhs_magisk_ramdisk.img}"

NAME="" PORT=5554 HEADLESS=0 FG=0 PROVISION=1
while [ $# -gt 0 ]; do
  case "$1" in
    --port) PORT="$2"; shift 2 ;;
    --headless) HEADLESS=1; shift ;;
    --foreground|--fg) FG=1; shift ;;
    --no-provision) PROVISION=0; shift ;;
    --) shift; break ;;
    -*) echo "unknown option: $1" >&2; exit 1 ;;
    *) [ -n "$NAME" ] || NAME="$1"; shift ;;
  esac
done

[ -n "$NAME" ] || { echo "usage: $0 <name> [--port 5554] [--headless] [--foreground] [--no-provision]" >&2; exit 1; }
AVD_DIR="$AVD_HOME/$NAME.avd"
[ -d "$AVD_DIR" ] || { echo "AVD not found: $NAME" >&2; exit 1; }

PROFILE_ID="" SIM_NUM="" TZ_VAL="" LOCALE_VAL="" SERIAL="" DEVICE_ID="" GPS_LAT="" GPS_LON=""
if [ -f "$AVD_DIR/profile.env" ]; then
  # shellcheck disable=SC1091
  . "$AVD_DIR/profile.env"
  PROFILE_ID="${PROFILE_ID:-}"
  DEVICE_ID="${DEVICE_ID:-}"
  SIM_NUM="${SIM_MCC:-}${SIM_MNC:-}"
  TZ_VAL="${TZ:-}"
  LOCALE_VAL="${LOCALE:-}"
fi

ARGS=(-avd "$NAME" -port "$PORT" -no-snapshot -no-boot-anim
      -ramdisk "$RAMDISK"
      -append-userspace-opt "androidboot.serialno=${SERIAL:-26101FDH2004AA}"
      -append-userspace-opt androidboot.qemu.avd_name=panther
      -append-userspace-opt androidboot.hardware.vulkan=adreno
      -dns-server 192.168.1.1,223.5.5.5)
[ -n "$PROFILE_ID" ] && ARGS+=(-append-userspace-opt "androidboot.qemu.profile=$PROFILE_ID")
[ -n "$DEVICE_ID" ] && ARGS+=(-append-userspace-opt "androidboot.qemu.device=$DEVICE_ID")
[ "$HEADLESS" = 1 ] && ARGS+=(-no-window)

# 启动完成后把 profile.env 里的默认 GPS 坐标灌进模拟器（每次启动都覆盖，
# 改 profile.env 的 GPS_LAT/GPS_LON 即可自定义位置，重启生效）
apply_gps_bg() {
  [ -n "$GPS_LAT" ] && [ -n "$GPS_LON" ] || return 0
  (
    SER="emulator-$PORT"
    "$ADB" -s "$SER" wait-for-device >/dev/null 2>&1 || exit 0
    for _ in $(seq 1 80); do
      b=$("$ADB" -s "$SER" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)
      [ "$b" = "1" ] && break
      sleep 3
    done
    sleep 2
    "$ADB" -s "$SER" emu geo fix "$GPS_LON" "$GPS_LAT" >/dev/null 2>&1 || true
  ) &
}

if [ "$FG" = 1 ]; then
  apply_gps_bg
  exec "$EMU" "${ARGS[@]}" "$@"
fi

nohup "$EMU" "${ARGS[@]}" "$@" > "$AVD_DIR/emulator.log" 2>&1 &
apply_gps_bg
echo $! > "$AVD_DIR/emulator.pid"
echo "[start] $NAME (port=$PORT, profile=${PROFILE_ID:-none}) pid=$(cat "$AVD_DIR/emulator.pid")"

[ "$PROVISION" = 1 ] || exit 0
[ -f "$AVD_DIR/.provisioned" ] && exit 0

SER="emulator-$PORT"
"$ADB" -s "$SER" wait-for-device

ok=0
for i in $(seq 1 80); do
  b=$("$ADB" -s "$SER" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)
  if [ "$b" = "1" ]; then ok=1; break; fi
  sleep 3
done
[ "$ok" = 1 ] || { echo "[provision] boot timeout" >&2; exit 1; }

# 等 Magisk 模块的 service.sh 把 profile 属性应用完
if [ -n "$SIM_NUM" ]; then
  for i in $(seq 1 20); do
    cur=$("$ADB" -s "$SER" shell getprop gsm.operator.numeric 2>/dev/null | tr -d '\r' || true)
    [ "$cur" = "$SIM_NUM" ] && break
    sleep 2
  done
fi

# 每台新机一个唯一 android_id
NEW_AID=$(openssl rand -hex 8)
"$ADB" -s "$SER" shell "settings put secure android_id $NEW_AID" || true
# 时区（立即生效）
if [ -n "$TZ_VAL" ]; then
  "$ADB" -s "$SER" shell "/debug_ramdisk/su -c 'setprop persist.sys.timezone $TZ_VAL'" >/dev/null 2>&1 || true
fi
# 语言（模块 post-fs-data 首启前已写好，这里仅兜底）
if [ -n "$LOCALE_VAL" ]; then
  cur_loc=$("$ADB" -s "$SER" shell getprop persist.sys.locale 2>/dev/null | tr -d '\r' || true)
  if [ "$cur_loc" != "$LOCALE_VAL" ]; then
    "$ADB" -s "$SER" shell "/debug_ramdisk/su -c 'setprop persist.sys.locale $LOCALE_VAL'" >/dev/null 2>&1 || true
    echo "[provision] locale -> $LOCALE_VAL (生效需重启一次)"
  fi
fi
# 清掉母版里 XHS 的旧数据（did/device 缓存），让它像新机
"$ADB" -s "$SER" shell "pm clear com.xingin.xhs" >/dev/null 2>&1 || true
# 清掉 GSF / GMS 数据，重置 GSF ID 与广告 ID（AAID）
"$ADB" -s "$SER" shell "pm clear com.google.android.gsf" >/dev/null 2>&1 || true
"$ADB" -s "$SER" shell "pm clear com.google.android.gms" >/dev/null 2>&1 || true

touch "$AVD_DIR/.provisioned"
echo "[provision] $NAME done (android_id=$NEW_AID)"
