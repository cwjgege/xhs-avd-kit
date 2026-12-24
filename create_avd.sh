#!/usr/bin/env bash
# 从母版 AVD 克隆一台新模拟器，并套用 profile（SIM/运营商/时区等）
#
# 用法:
#   ./create_avd.sh <name> --profile <cn_xhs|us_tiktok> [--device <id|auto>] [--template rooted_xhs] [--ram 2G] [--cores 4]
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
DEVICE=""
RAM=""
CORES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --profile)  PROFILE="$2"; shift 2 ;;
    --device)   DEVICE="$2"; shift 2 ;;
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
      "$NEW/emulator-user.ini" "$NEW/.provisioned" "$NEW/netsim.ini"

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

# ---- SIM 随机化：保留运营商前缀，重新生成 IMSI/ICCID（含 Luhn 校验位）----
if [ -n "${SIM_ID:-}" ] && command -v python3 >/dev/null 2>&1 && [ -f "$NEW/modem_simulator/iccprofile_for_sim0.xml" ]; then
  python3 - "$NEW/modem_simulator/iccprofile_for_sim0.xml" "${SIM_MCC:-}" "${SIM_MNC:-}" <<'SIMPATH'
import random, re, sys
path, mcc, mnc = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path, encoding='utf-8').read()
imsi = re.search(r'<CIMI>(\d{15})</CIMI>', text)
if imsi:
    old = imsi.group(1)
    prefix = mcc + mnc if re.fullmatch(r'\d{3}', mcc) and re.fullmatch(r'\d{2,3}', mnc) else old[:5]
    new = prefix + ''.join(random.choice('0123456789') for _ in range(15 - len(prefix)))
    text = text.replace('<CIMI>%s</CIMI>' % old, '<CIMI>%s</CIMI>' % new)
ccid = re.search(r'<CCID>(\d{20})</CCID>', text)
if ccid:
    old = ccid.group(1)
    payload = old[:8] + ''.join(random.choice('0123456789') for _ in range(11))
    total = 0
    for i, ch in enumerate(reversed(payload)):
        d = int(ch) * (2 if i % 2 == 0 else 1)
        total += d - 9 if d > 9 else d
    new = payload + str((10 - total % 10) % 10)
    text = text.replace('<CCID>%s</CCID>' % old, '<CCID>%s</CCID>' % new)
    old_hex = ''.join(old[i+1] + old[i] for i in range(0, 20, 2))
    new_hex = ''.join(new[i+1] + new[i] for i in range(0, 20, 2))
    text = text.replace(old_hex, new_hex)
open(path, 'w', encoding='utf-8').write(text)
SIMPATH
fi

# ---- 机型：默认自动随机，创建时固定写入 profile.env（模块据此套用指纹档案）----
DEVICES=(pixel7 pixel8 pixel9 xiaomi14 redmi_note13_pro redmi_k40s galaxy_s24 galaxy_s23 xperia_1_v xperia_1_vi)
if [ -z "$DEVICE" ] || [ "$DEVICE" = "auto" ]; then
  DEVICE="${DEVICES[$((RANDOM % ${#DEVICES[@]}))]}"
fi
case " ${DEVICES[*]} " in
  *" $DEVICE "*) ;;
  *) echo "unknown device: $DEVICE (allowed: ${DEVICES[*]} or auto)" >&2; exit 1 ;;
esac
echo "[create] device=$DEVICE"

# ---- profile 写进 AVD 目录（start_avd.sh 会读它），并生成唯一 serial ----
cp "$KIT_DIR/profiles/$PROFILE.env" "$NEW/profile.env"

# ---- 每台克隆唯一的默认 GPS 坐标（城市圈内随机偏移）与蓝牙 MAC ----
# GPS_LAT/GPS_LON 写进 profile.env，之后可随时手动改；蓝牙 MAC 写 netsim.ini
# （netsimd 以大步序读取、Android 显示时字节序相反，所以这里反序写入）
if command -v python3 >/dev/null 2>&1; then
  python3 - "$NEW/profile.env" "$PROFILE" "$NEW/netsim.ini" <<'GEOJSON'
import math, random, re, sys
path, profile, netsim = sys.argv[1:4]
fields = {}
for line in open(path, encoding='utf-8'):
    m = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)=(.*)$', line.strip())
    if m:
        fields[m.group(1)] = m.group(2).strip()
centers = {'cn_xhs': (31.2304, 121.4737, 6.0), 'us_tiktok': (34.0522, -118.2437, 10.0)}
def num(key):
    try:
        return float(fields.get(key, ''))
    except ValueError:
        return None
lat, lon, radius = num('GPS_CENTER_LAT'), num('GPS_CENTER_LON'), num('GPS_RADIUS_KM')
if lat is None or lon is None:
    fallback = centers.get(profile)
    if not fallback:
        sys.exit(0)
    lat, lon = fallback[0], fallback[1]
    if radius is None:
        radius = fallback[2]
radius = max(0.1, min(radius if radius is not None else 8.0, 100.0))
angle = random.random() * math.pi * 2
distance = radius * math.sqrt(random.random())
north = distance / 111.32 * math.sin(angle)
east = distance / (111.32 * math.cos(math.radians(lat))) * math.cos(angle)
glat, glon = round(lat + north, 6), round(lon + east, 6)
mac = bytearray(random.getrandbits(8) for _ in range(6))
mac[0] = (mac[0] & 0xfe) | 0x02
bt = ':'.join('%02X' % b for b in mac)
open(netsim, 'w', encoding='utf-8').write(
    'bluetooth.address = ' + ':'.join('%02X' % b for b in reversed(mac)) + '\n')
with open(path, 'a', encoding='utf-8') as f:
    f.write('GPS_LAT=%s\nGPS_LON=%s\nBLUETOOTH_MAC=%s\n' % (glat, glon, bt))
GEOJSON
fi
echo "DEVICE_ID=$DEVICE" >> "$NEW/profile.env"
echo "SERIAL=26$(openssl rand -hex 6 | tr 'a-f' 'A-F')" >> "$NEW/profile.env"

# ---- 可选：覆盖 RAM / CPU 核数 ----
[ -n "$RAM" ]   && sed -i '' -E "s|^hw\.ramSize=.*|hw.ramSize=${RAM}|" "$NEW/config.ini"
[ -n "$CORES" ] && sed -i '' -E "s|^hw\.cpu\.ncore=.*|hw.cpu.ncore=${CORES}|" "$NEW/config.ini"

echo "[create] done: $NAME"
echo "  start: $KIT_DIR/start_avd.sh $NAME"
