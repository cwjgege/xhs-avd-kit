#!/usr/bin/env bash
# 从母版 AVD 克隆一台新模拟器，并套用 profile（SIM/运营商/时区等）
#
# 用法:
#   ./create_avd.sh <name> --profile <cn_xhs|us_tiktok> [--template rooted_xhs] [--ram 2G] [--cores 4]
#
# 说明:
#   - 母版默认是 ~/.android/avd/rooted_xhs.avd（已 root + Magisk + Zygisk Next + xhs_disguise 模块）
#   - 新 AVD 会复制母版的 userdata（Magisk 模块/隐藏/伪装都在里面），再按 profile 换 SIM
#   - 新机的 android_id / XHS 数据会在 start_avd.sh 首次启动时重置（provision）
set -euo pipefail

KIT_DIR="$(cd "$(dirname "$0")" && pwd)"
SDK="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
AVD_HOME="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
TEMPLATE="${TEMPLATE:-rooted_xhs}"

usage() {
  sed -n '4,5p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
}

NAME=""
PROFILE=""
RAM=""
CORES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --profile)  PROFILE="$2"; shift 2 ;;
    --template) TEMPLATE="$2"; shift 2 ;;
    --ram)      RAM="$2"; shift 2 ;;
    --cores)    CORES="$2"; shift 2 ;;
    -h|--help)  usage ;;
    -*)         echo "unknown option: $1" >&2; exit 1 ;;
    *)          [ -n "$NAME" ] || NAME="$1"; shift ;;
  esac
done

[ -n "$NAME" ] || usage
[ -n "$PROFILE" ] || { echo "missing --profile" >&2; exit 1; }
[ -f "$KIT_DIR/profiles/$PROFILE.env" ] || { echo "no such profile: $PROFILE" >&2; exit 1; }
[ -d "$AVD_HOME/$TEMPLATE.avd" ] || { echo "template AVD not found: $AVD_HOME/$TEMPLATE.avd" >&2; exit 1; }
if [ -e "$AVD_HOME/$NAME.avd" ] || [ -e "$AVD_HOME/$NAME.ini" ]; then
  echo "AVD already exists: $NAME" >&2; exit 1
fi

# shellcheck disable=SC1090
. "$KIT_DIR/profiles/$PROFILE.env"

NEW="$AVD_HOME/$NAME.avd"

if [ -f "$AVD_HOME/$TEMPLATE.avd/hardware-qemu.ini.lock" ]; then
  echo "[create] WARN: template AVD ($TEMPLATE) seems to be running; stopping it first is recommended" >&2
fi

echo "[create] clone $TEMPLATE -> $NAME (profile=$PROFILE, sim=${SIM_ID:-default})"

# APFS 上 cp -c 是写时复制（瞬间完成、省磁盘）；失败(非 APFS)则退回普通拷贝
if command -v cp >/dev/null && cp -c -R "$AVD_HOME/$TEMPLATE.avd" "$NEW" 2>/dev/null; then
  :
else
  cp -R "$AVD_HOME/$TEMPLATE.avd" "$NEW"
fi

# 清理运行时文件/快照（避免带上母版的瞬时状态）
rm -rf "$NEW/snapshots" "$NEW/tmpAdbCmds"
rm -f "$NEW/hardware-qemu.ini" "$NEW/hardware-qemu.ini.lock" "$NEW/multiinstance.lock" \
      "$NEW/bootcompleted.ini" "$NEW/read-snapshot.txt" "$NEW/emu-launch-params.txt" \
      "$NEW/emulator-user.ini" "$NEW/.provisioned"

# config.ini / .ini
sed -i '' -e "s/${TEMPLATE}/${NAME}/g" "$NEW/config.ini" 2>/dev/null || true
cat > "$AVD_HOME/$NAME.ini" <<INI
avd.ini.encoding=UTF-8
path=$NEW
path.rel=avd/$NAME.avd
target=android-35
INI

# ---- SIM / 运营商（改 AVD 自己的 modem_simulator 文件，持久生效）----
if [ -n "${SIM_ID:-}" ]; then
  [ -f "$KIT_DIR/sim/$SIM_ID.icc.xml" ] || { echo "missing sim icc: $KIT_DIR/sim/$SIM_ID.icc.xml" >&2; exit 1; }
  cp "$KIT_DIR/sim/$SIM_ID.icc.xml" "$NEW/modem_simulator/iccprofile_for_sim0.xml"
  cp "$KIT_DIR/sim/numeric_operator.xml" "$NEW/modem_simulator/etc/modem_simulator/files/numeric_operator.xml"
fi

# ---- profile 写进 AVD 目录（start_avd.sh 会读它），并生成唯一 serial ----
cp "$KIT_DIR/profiles/$PROFILE.env" "$NEW/profile.env"
echo "SERIAL=26$(openssl rand -hex 6 | tr 'a-f' 'A-F')" >> "$NEW/profile.env"

# ---- 可选：覆盖 RAM / CPU 核数 ----
[ -n "$RAM" ]   && sed -i '' -E "s|^hw\.ramSize=.*|hw.ramSize=${RAM}|" "$NEW/config.ini"
[ -n "$CORES" ] && sed -i '' -E "s|^hw\.cpu\.ncore=.*|hw.cpu.ncore=${CORES}|" "$NEW/config.ini"

echo "[create] done: $NAME"
echo "  start: $KIT_DIR/start_avd.sh $NAME"
