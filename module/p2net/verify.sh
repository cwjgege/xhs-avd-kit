#!/system/bin/sh
# P2 网络痕迹治理模块 · 设备侧只读校验（不修改任何状态；不依赖 timeout）
# 用法（推荐 root；部分检查在非 root 时会尝试 su -c）:
#   sh /data/adb/modules/p2net/verify.sh [--expect applied|baseline]
#       [--allow-fec0] [--wifi-ax] [--ping] [--wait SEC]
# 说明:
#   --expect applied   （默认）校验 P0 + 当前 stage 的 P1 IPv6 项
#   --expect baseline  校验回滚后的 5562 基线（代理/Ethernet/data_roaming/accept_ra）
#   --allow-fec0        applied 模式下 fec0/RA 路由残留降级为 WARN（用于灰度验证）
#   --wifi-ax           额外校验 Wi-Fi 5GHz 且 standard >= 4（需 netsimd 参数已改并重启）
#   --ping              额外 ping -c 1 8.8.8.8
#   --wait SEC          只读轮询最多 SEC 秒等待已收敛（boot/WiFi 重连后 framework 会把
#                       wlan0 accept_ra 临时写回 2、重新装入 fec0/RA 路由；默认 0=立即校验）
set -u

case "$0" in
  */*) MODDIR="${0%/*}" ;;
  *) MODDIR="$(pwd)" ;;
esac
[ -f "$MODDIR/common.sh" ] || MODDIR=/data/adb/modules/p2net
. "$MODDIR/common.sh"

EXPECT="applied"
ALLOW_FEC0=0
WIFI_AX=0
PING=0
WAIT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --expect) EXPECT="${2:-}"; shift 2 ;;
    --expect=*) EXPECT="${1#*=}"; shift ;;
    --allow-fec0) ALLOW_FEC0=1; shift ;;
    --wifi-ax) WIFI_AX=1; shift ;;
    --ping) PING=1; shift ;;
    --wait) WAIT="${2:-0}"; shift 2 ;;
    --wait=*) WAIT="${1#*=}"; shift ;;
    -h|--help)
      echo "用法: sh verify.sh [--expect applied|baseline] [--allow-fec0] [--wifi-ax] [--ping] [--wait SEC]"
      exit 0
      ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done
case "$EXPECT" in applied|baseline) ;; *) echo "EXPECT 只能是 applied/baseline" >&2; exit 2 ;; esac
case "$WAIT" in ''|*[!0-9]*) echo "WAIT 必须是非负整数秒" >&2; exit 2 ;; esac

WORK="${TMPDIR:-/data/local/tmp}/p2net_verify.$$"
mkdir -p "$WORK" 2>/dev/null || { echo "ERROR: 无法创建临时目录 $WORK" >&2; exit 2; }
trap 'rm -rf "$WORK"' 0

FAIL=0
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAIL=$((FAIL + 1)); }
warn() { echo "WARN  $*"; }
info() { echo "INFO  $*"; }

getg() { settings get global "$1" 2>/dev/null | tr -d '\r' | head -n 1; }

# --wait SEC: 只读轮询等待收敛（不修改状态）。默认 0 立即采集，语义与严格校验不变。
if [ "$WAIT" -gt 0 ]; then
  _wi=0
  while [ "$_wi" -lt "$WAIT" ]; do
    _ready=1
    if [ "$EXPECT" = applied ]; then
      _wst="$(get_stage)"
      if [ "$_wst" != "lowrisk" ]; then
        for _wif in eth0 wlan0; do
          _wra="$(read_sysctl "$IPV6_CONF_DIR/$_wif/accept_ra" 2>/dev/null | tr -d ' \r\n')"
          _wac="$(read_sysctl "$IPV6_CONF_DIR/$_wif/autoconf" 2>/dev/null | tr -d ' \r\n')"
          [ "$_wra" = "0" ] && [ "$_wac" = "0" ] || _ready=0
        done
        if ip_cmd -6 addr show 2>/dev/null | grep -q 'fec0'; then _ready=0; fi
        if ip_cmd -6 route show table all 2>/dev/null | grep -Eq 'fec0|^default .*via fe80::2( |$)'; then _ready=0; fi
        if dumpsys connectivity 2>/dev/null | grep -Eq 'fec0|::/0 -> fe80::2'; then _ready=0; fi
      fi
      if dumpsys ethernet 2>/dev/null | grep -q 'Ethernet State: disabled'; then
        ip_cmd -4 addr show dev eth0 2>/dev/null | grep -q 'inet 10\.0\.2\.15/24' || _ready=0
      fi
      _wwc="$(ip_cmd -4 addr show dev wlan0 2>/dev/null | grep -c 'inet ' 2>/dev/null || true)"
      case "$_wwc" in ''|*[!0-9]*) _wwc=0 ;; esac
      [ "$_wwc" -eq 1 ] || _ready=0
    fi
    [ "$_ready" = 1 ] && break
    _wi=$((_wi + 1))
    [ "$_wi" -lt "$WAIT" ] && sleep 1
  done
fi

# ---- 采集 ----
settings list global > "$WORK/settings_global.txt" 2>/dev/null || true
dumpsys connectivity > "$WORK/connectivity.txt" 2>&1 || true
dumpsys ethernet > "$WORK/ethernet.txt" 2>&1 || true
cmd wifi status > "$WORK/wifi_status.txt" 2>&1 || true
ip_cmd addr show > "$WORK/ip_addr.txt" 2>&1 || true
ip_cmd -4 addr show dev wlan0 > "$WORK/ip4_wlan0.txt" 2>&1 || true
ip_cmd -4 addr show dev eth0 > "$WORK/ip4_eth0.txt" 2>&1 || true
ip_cmd -6 addr show > "$WORK/ip6_addr.txt" 2>&1 || true
ip_cmd -6 route show table all > "$WORK/ip6_route.txt" 2>&1 || true
for _if in eth0 wlan0; do
  read_sysctl "$IPV6_CONF_DIR/$_if/accept_ra" > "$WORK/v6_${_if}_ra.txt" 2>/dev/null || true
  read_sysctl "$IPV6_CONF_DIR/$_if/autoconf" > "$WORK/v6_${_if}_ac.txt" 2>/dev/null || true
done

STAGE="$(get_stage)"
hp="$(getg http_proxy)"
host="$(getg global_http_proxy_host)"
port="$(getg global_http_proxy_port)"
excl="$(getg global_http_proxy_exclusion_list)"
pac="$(getg global_proxy_pac_url)"
roam="$(getg data_roaming)"
ethernet_line="$(grep -m1 'Ethernet State:' "$WORK/ethernet.txt" 2>/dev/null | tr -d '\r' | sed 's/^[[:space:]]*//' || true)"

echo "== P2 网络痕迹校验: expect=$EXPECT serial=$(getprop ro.serialno 2>/dev/null) stage=$STAGE =="
info "http_proxy='$hp' host='$host' port='$port' excl='$excl' pac='$pac' data_roaming='$roam'"
info "ethernet: ${ethernet_line:-<empty>}"
if [ -e "$ROLLBACK_FLAG" ]; then
  info "rollback flag: present ($ROLLBACK_FLAG)"
else
  info "rollback flag: absent"
fi
if [ -f "$GUARD_PID_FILE" ]; then
  _gp="$(cat "$GUARD_PID_FILE" 2>/dev/null | tr -d ' \r\n')"
  if pid_alive "$_gp"; then
    info "guard: alive pid=$_gp"
  else
    info "guard: pidfile stale pid=$_gp"
  fi
else
  info "guard: no pidfile"
fi

# ---- 代理 / roaming ----
if [ "$EXPECT" = baseline ]; then
  case "$hp" in
    *10.0.2.2:1082*) pass "http_proxy 已恢复为 10.0.2.2:1082" ;;
    *) fail "http_proxy 未恢复为 10.0.2.2:1082（实际: '$hp'）" ;;
  esac
  [ "$host" = "10.0.2.2" ] && pass "global_http_proxy_host=10.0.2.2" || fail "global_http_proxy_host='$host'（期望 10.0.2.2）"
  [ "$port" = "1082" ] && pass "global_http_proxy_port=1082" || fail "global_http_proxy_port='$port'（期望 1082）"
  [ "$roam" = "1" ] && pass "data_roaming=1" || fail "data_roaming='$roam'（基线为 1）"
else
  case "$hp" in
    ':0'|'null'|'') pass "http_proxy 已清空（'$hp'）" ;;
    *) fail "http_proxy 未清空（实际: '$hp'，应 :0 或 null）" ;;
  esac
  case "$hp" in
    *10.0.2.2*|*:1082*) fail "http_proxy 仍含 10.0.2.2 / 1082" ;;
    *) pass "http_proxy 不含 10.0.2.2 / 1082" ;;
  esac
  for _pair in "global_http_proxy_host=$host" "global_http_proxy_port=$port" \
               "global_http_proxy_exclusion_list=$excl" "global_proxy_pac_url=$pac"; do
    _k="${_pair%%=*}"
    _v="${_pair#*=}"
    case "$_v" in
      ''|'null') pass "$_k 为空/已删除" ;;
      *) fail "$_k 残留: '$_v'" ;;
    esac
  done
  [ "$roam" = "0" ] && pass "data_roaming=0" || fail "data_roaming='$roam'（应为 0）"
  [ -e "$ROLLBACK_FLAG" ] && fail "存在 rolled_back 标记（回滚后仍按 applied 校验）" || pass "无 rolled_back 标记"
fi

# ---- Ethernet transport ----
if [ "$EXPECT" = baseline ]; then
  if grep -q 'Ethernet State: enabled' "$WORK/ethernet.txt"; then
    pass "Ethernet State: enabled"
  else
    fail "Ethernet State 未恢复 enabled（当前: ${ethernet_line:-unknown}）"
  fi
  if grep -q 'Transports: ETHERNET' "$WORK/connectivity.txt" || grep -q 'ni{Ethernet' "$WORK/connectivity.txt"; then
    pass "ETHERNET NetworkAgent 已恢复"
  else
    fail "connectivity 无 ETHERNET NetworkAgent"
  fi
else
  if grep -q 'Ethernet State: disabled' "$WORK/ethernet.txt"; then
    pass "Ethernet State: disabled"
  else
    fail "Ethernet State 未 disabled（当前: ${ethernet_line:-unknown}）"
  fi
  if grep -q 'Transports: ETHERNET' "$WORK/connectivity.txt" || grep -q 'ni{Ethernet' "$WORK/connectivity.txt"; then
    fail "connectivity 仍含 ETHERNET transport/agent"
  else
    pass "connectivity 无 ETHERNET transport/agent"
  fi
fi

# ---- 两模式通用：MOBILE/WIFI 与网卡不变量 ----
if grep -q 'ni{WIFI' "$WORK/connectivity.txt"; then pass "存在 WIFI NetworkAgent"; else fail "缺少 WIFI NetworkAgent"; fi
if grep -q 'ni{MOBILE' "$WORK/connectivity.txt"; then pass "存在 MOBILE NetworkAgent"; else fail "缺少 MOBILE NetworkAgent"; fi
if grep 'ni{MOBILE' "$WORK/connectivity.txt" 2>/dev/null | grep -q 'InterfaceName: eth0'; then
  pass "MOBILE LinkProperties 仍为 eth0（未 down eth0）"
else
  fail "MOBILE LinkProperties 缺 InterfaceName: eth0"
fi
if grep 'ni{WIFI' "$WORK/connectivity.txt" 2>/dev/null | grep -q 'InterfaceName: wlan0'; then
  pass "WIFI LinkProperties 为 wlan0"
else
  fail "WIFI LinkProperties 缺 InterfaceName: wlan0"
fi
if grep -Eq '^[0-9]+: eth0: <[^>]*UP' "$WORK/ip_addr.txt" && grep -q 'inet 10\.0\.2\.15/24' "$WORK/ip4_eth0.txt"; then
  pass "eth0 UP 且保留 10.0.2.15/24"
else
  fail "eth0 非 UP 或丢失 10.0.2.15/24"
fi
_wlan_v4="$(grep -c 'inet ' "$WORK/ip4_wlan0.txt" 2>/dev/null || true)"
[ -n "$_wlan_v4" ] || _wlan_v4=0
if [ "$_wlan_v4" -eq 1 ]; then
  pass "wlan0 仅 1 个 IPv4"
else
  fail "wlan0 IPv4 数为 $_wlan_v4（应仅 1 个）"
fi
if grep -q '10.0.2.22' "$WORK/ip4_wlan0.txt" "$WORK/ip_addr.txt"; then
  fail "wlan0 仍有旧双地址 10.0.2.22"
else
  pass "无旧双 IPv4 10.0.2.22"
fi
if grep -q 'Wifi is connected to' "$WORK/wifi_status.txt"; then
  pass "WiFi 处于已连接状态"
else
  fail "WiFi 未连接"
fi
if grep -q 'IS_VALIDATED' "$WORK/connectivity.txt"; then
  pass "存在已验证网络（IS_VALIDATED）"
else
  fail "无 IS_VALIDATED（网络验证失败）"
fi

# ---- IPv6 ----
if [ "$EXPECT" = baseline ]; then
  for _if in eth0 wlan0; do
    _ra="$(tr -d ' \r\n' < "$WORK/v6_${_if}_ra.txt" 2>/dev/null || true)"
    _ac="$(tr -d ' \r\n' < "$WORK/v6_${_if}_ac.txt" 2>/dev/null || true)"
    if [ "$_ra" = "2" ] && [ "$_ac" = "1" ]; then
      pass "IPv6 $_if 基线 sysctl accept_ra=2 autoconf=1"
    else
      fail "IPv6 $_if sysctl accept_ra=${_ra:-missing} autoconf=${_ac:-missing}（基线 2/1）"
    fi
  done
else
  if [ "$STAGE" = "lowrisk" ]; then
    info "stage=lowrisk：跳过 IPv6 sysctl/fec0 严格校验"
    if grep -q 'fec0' "$WORK/connectivity.txt" || grep -q 'fec0' "$WORK/ip6_addr.txt"; then
      warn "仍存在 fec0::（lowrisk 阶段未启用 P1 IPv6）"
    fi
  else
    for _if in eth0 wlan0; do
      _ra="$(tr -d ' \r\n' < "$WORK/v6_${_if}_ra.txt" 2>/dev/null || true)"
      _ac="$(tr -d ' \r\n' < "$WORK/v6_${_if}_ac.txt" 2>/dev/null || true)"
      if [ "$_ra" = "0" ] && [ "$_ac" = "0" ]; then
        pass "IPv6 $_if accept_ra=0 autoconf=0"
      else
        fail "IPv6 $_if sysctl accept_ra=${_ra:-missing} autoconf=${_ac:-missing}（应 0/0）"
      fi
    done
    if grep -q 'fec0' "$WORK/ip6_addr.txt" || grep -q 'fec0' "$WORK/ip6_route.txt" || grep -q 'fec0' "$WORK/connectivity.txt"; then
      if [ "$ALLOW_FEC0" = 1 ]; then
        warn "仍存在 fec0::（ip addr/route 或 LinkProperties）"
      else
        fail "仍存在 fec0::（ip -6 addr/route 或 LinkProperties）"
      fi
    else
      pass "无 fec0::（ip -6 addr/route + LinkProperties）"
    fi
    if grep -Eq '^default .*via fe80::2( |$)' "$WORK/ip6_route.txt" || grep -q '::/0 -> fe80::2' "$WORK/connectivity.txt"; then
      if [ "$ALLOW_FEC0" = 1 ]; then
        warn "仍存在 ::/0 -> fe80::2 (proto ra) 默认路由"
      else
        fail "仍存在 ::/0 -> fe80::2 (proto ra) 默认路由"
      fi
    else
      pass "无 ::/0 -> fe80::2 RA 默认路由"
    fi
    if grep -q 'fe80:' "$WORK/ip6_addr.txt"; then
      pass "保留 fe80:: link-local"
    else
      warn "未见 fe80:: link-local（确认接口/网络状态）"
    fi
  fi
fi

# ---- 可选：Wi-Fi 5GHz / standard ----
if [ "$WIFI_AX" = 1 ]; then
  if grep -Eq 'Wi-Fi standard: ([4-9]|[1-9][0-9])' "$WORK/wifi_status.txt"; then
    pass "Wi-Fi standard >= 4"
  else
    fail "Wi-Fi standard 仍为 legacy/低版本"
  fi
  if grep -Eq 'Frequency: 5[0-9][0-9][0-9]MHz' "$WORK/wifi_status.txt"; then
    pass "频率为 5GHz"
  else
    fail "频率不在 5GHz（当前非 5xxxMHz）"
  fi
else
  if grep -q 'Wi-Fi standard: 1' "$WORK/wifi_status.txt" || grep -q 'Frequency: 2437MHz' "$WORK/wifi_status.txt"; then
    warn "Wi-Fi 指纹仍为 standard 1 / 2437MHz（需改 netsimd 启动参数并重启后生效）"
  fi
fi

# ---- 可选：ping ----
if [ "$PING" = 1 ]; then
  _pout="$(ping -c 1 8.8.8.8 2>&1 | tr -d '\r')"
  case "$_pout" in
    *"1 received"*|*"1 packets received"*) pass "ping 8.8.8.8 成功" ;;
    *) fail "ping 8.8.8.8 失败: $_pout" ;;
  esac
fi

echo "----"
if [ "$FAIL" -eq 0 ]; then
  echo "RESULT: PASS ($EXPECT)"
else
  echo "RESULT: FAIL ($FAIL 项) ($EXPECT)"
fi
[ "$FAIL" -eq 0 ]
