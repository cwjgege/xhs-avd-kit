#!/system/bin/sh
# common.sh - P2 网络痕迹治理模块共享函数（POSIX sh；Android mksh 可用）
# 运行期状态目录：/data/adb/p2net（备份、日志、守护 PID、回滚标记）
# 约束：不 down eth0；不动宿主 127.0.0.1:1082 / emu proxy；不依赖 timeout。
# v1.1：EthernetTracker 禁用后会关掉 Ethernet IpClient（eth0 丢失 10.0.2.15/24），
#       模块在禁用后静态恢复 eth0 IPv4 并清理 wlan0 多余 IPv4；IPv6 增加
#       accept_ra_defrtr/accept_ra_pinfo=0 并在 apply/guard 中多轮纠偏。

MODDIR="${MODDIR:-/data/adb/modules/p2net}"
STATE_DIR="${P2NET_STATE_DIR:-/data/adb/p2net}"
BACKUP_DIR="$STATE_DIR/backup"
LOG_FILE="$STATE_DIR/p2net.log"
GUARD_PID_FILE="$STATE_DIR/guard.pid"
ROLLBACK_FLAG="$STATE_DIR/rolled_back"
STAGE_FILE="$STATE_DIR/stage"
ETH0_STATIC_FLAG="$STATE_DIR/eth0_static"
IP_BIN="${P2NET_IP_BIN:-/system/bin/ip}"
IPV6_CONF_DIR="${P2NET_IPV6_CONF_DIR:-/proc/sys/net/ipv6/conf}"
IPV6_KEYS="accept_ra autoconf accept_ra_defrtr accept_ra_pinfo"

PATH="/system/bin:/system/xbin:/vendor/bin:/debug_ramdisk:/data/adb/magisk:$PATH"
export PATH

if [ "$(id -u 2>/dev/null)" = "0" ]; then
  P2NET_ROOT=1
else
  P2NET_ROOT=0
fi

log() {
  _p2_ts="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
  [ -n "$_p2_ts" ] || _p2_ts="boot"
  _p2_line="[$_p2_ts] $*"
  echo "$_p2_line"
  if [ -d "$STATE_DIR" ] || mkdir -p "$STATE_DIR" 2>/dev/null; then
    printf '%s\n' "$_p2_line" >> "$LOG_FILE" 2>/dev/null
  fi
}

ensure_state_dir() {
  [ -d "$STATE_DIR" ] || mkdir -p "$STATE_DIR" 2>/dev/null
  [ -d "$BACKUP_DIR" ] || mkdir -p "$BACKUP_DIR" 2>/dev/null
}

rotate_log() {
  [ -f "$LOG_FILE" ] || return 0
  _p2_size="$(wc -c < "$LOG_FILE" 2>/dev/null | tr -d ' \r\n')"
  case "$_p2_size" in ''|*[!0-9]*) return 0 ;; esac
  if [ "$_p2_size" -gt 262144 ]; then
    tail -n 300 "$LOG_FILE" > "$LOG_FILE.tmp" 2>/dev/null && \
      mv "$LOG_FILE.tmp" "$LOG_FILE" 2>/dev/null
  fi
  return 0
}

get_stage() {
  if [ -f "$STAGE_FILE" ]; then
    _p2_st="$(cat "$STAGE_FILE" 2>/dev/null | tr -d ' \r\n')"
    case "$_p2_st" in
      lowrisk|ipv6|all) echo "$_p2_st"; return 0 ;;
    esac
  fi
  echo all
}

settings_get() {
  settings get global "$1" 2>/dev/null | tr -d '\r' | head -n 1
}

read_sysctl() {
  if [ "$P2NET_ROOT" = 1 ]; then
    cat "$1" 2>/dev/null
  elif command -v su >/dev/null 2>&1; then
    su -c "cat '$1'" 2>/dev/null
  else
    cat "$1" 2>/dev/null
  fi
}

write_sysctl() {
  _p2_sp="$1"
  _p2_sv="$2"
  _p2_sd="${_p2_sp%/*}"
  [ -d "$_p2_sd" ] || return 1
  if [ "$P2NET_ROOT" = 1 ]; then
    echo "$_p2_sv" > "$_p2_sp" 2>/dev/null
  elif command -v su >/dev/null 2>&1; then
    su -c "echo $_p2_sv > '$_p2_sp'" >/dev/null 2>&1
  else
    echo "$_p2_sv" > "$_p2_sp" 2>/dev/null
  fi
}

ip_available() {
  [ -x "$IP_BIN" ]
}

ip_cmd() {
  ip_available || return 127
  if [ "$P2NET_ROOT" = 1 ]; then
    "$IP_BIN" "$@" 2>/dev/null
  elif command -v su >/dev/null 2>&1; then
    su -c "$IP_BIN $*" 2>/dev/null
  else
    "$IP_BIN" "$@" 2>/dev/null
  fi
}

pid_alive() {
  _p2_pp="$1"
  [ -n "$_p2_pp" ] || return 1
  if [ "$P2NET_ROOT" = 1 ]; then
    kill -0 "$_p2_pp" 2>/dev/null
  elif command -v su >/dev/null 2>&1; then
    su -c "kill -0 $_p2_pp" >/dev/null 2>&1
  else
    kill -0 "$_p2_pp" 2>/dev/null
  fi
}

kill_pid() {
  _p2_kp="$1"
  _p2_sig="$2"
  if [ -n "$_p2_sig" ]; then
    _p2_kcmd="kill -$_p2_sig $_p2_kp"
  else
    _p2_kcmd="kill $_p2_kp"
  fi
  if [ "$P2NET_ROOT" = 1 ]; then
    sh -c "$_p2_kcmd" >/dev/null 2>&1
  elif command -v su >/dev/null 2>&1; then
    su -c "$_p2_kcmd" >/dev/null 2>&1
  else
    sh -c "$_p2_kcmd" >/dev/null 2>&1
  fi
}

ensure_settings_backup() {
  ensure_state_dir
  [ -f "$BACKUP_DIR/.settings_done" ] && return 0
  command -v settings >/dev/null 2>&1 || return 1
  for _p2_k in http_proxy global_http_proxy_host global_http_proxy_port \
               global_http_proxy_exclusion_list global_proxy_pac_url data_roaming; do
    if [ ! -f "$BACKUP_DIR/settings_$_p2_k" ]; then
      settings_get "$_p2_k" > "$BACKUP_DIR/settings_$_p2_k" 2>/dev/null
    fi
  done
  : > "$BACKUP_DIR/.settings_done" 2>/dev/null
  log "backup: captured guest settings baseline into $BACKUP_DIR"
  return 0
}

ipv6_backup_capture_one() {
  _p2_bi="$1"
  _p2_bd="$IPV6_CONF_DIR/$_p2_bi"
  [ -d "$_p2_bd" ] || return 1
  mkdir -p "$BACKUP_DIR" 2>/dev/null
  for _p2_bf in $IPV6_KEYS; do
    [ -e "$_p2_bd/$_p2_bf" ] || continue
    _p2_bpath="$BACKUP_DIR/ipv6_${_p2_bi}_${_p2_bf}"
    if [ ! -f "$_p2_bpath" ]; then
      read_sysctl "$_p2_bd/$_p2_bf" | tr -d ' \r\n' > "$_p2_bpath" 2>/dev/null
    fi
  done
  return 0
}

apply_proxy() {
  _p2_v="$(settings_get http_proxy)"
  case "$_p2_v" in
    ':0'|'null'|'') ;;
    *) settings put global http_proxy :0 2>/dev/null
       log "proxy: http_proxy '$_p2_v' -> :0" ;;
  esac
  for _p2_k in global_http_proxy_host global_http_proxy_port \
               global_http_proxy_exclusion_list global_proxy_pac_url; do
    _p2_v="$(settings_get "$_p2_k")"
    case "$_p2_v" in
      ''|'null') ;;
      *) settings delete global "$_p2_k" 2>/dev/null
         log "proxy: deleted $_p2_k (was '$_p2_v')" ;;
    esac
  done
  return 0
}

apply_roaming() {
  _p2_v="$(settings_get data_roaming)"
  [ "$_p2_v" = "0" ] && return 0
  settings put global data_roaming 0 2>/dev/null
  log "settings: data_roaming '$_p2_v' -> 0"
  return 0
}

# 写 eth0/wlan0 的 IPv6 sysctl：
#   accept_ra=0 autoconf=0 是目标；
#   额外 accept_ra_defrtr=0 / accept_ra_pinfo=0 让 framework 把 accept_ra 重置为 2
#   的瞬时窗口也不会装入 RA 默认路由/fec0 前缀路由（belt & suspenders）。
# 设置全局 IPV6_CHANGED=1 表示本轮确有写入，供 guard 追加一次 flush。
apply_ipv6_sysctl() {
  IPV6_CHANGED=0
  for _p2_if in eth0 wlan0; do
    _p2_dir="$IPV6_CONF_DIR/$_p2_if"
    [ -d "$_p2_dir" ] || continue
    ipv6_backup_capture_one "$_p2_if"
    for _p2_f in $IPV6_KEYS; do
      _p2_path="$_p2_dir/$_p2_f"
      [ -e "$_p2_path" ] || continue
      _p2_cur="$(read_sysctl "$_p2_path" | tr -d ' \r\n')"
      if [ "$_p2_cur" != "0" ]; then
        write_sysctl "$_p2_path" 0
        _p2_new="$(read_sysctl "$_p2_path" | tr -d ' \r\n')"
        if [ "$_p2_new" = "0" ]; then
          log "ipv6: $_p2_if/$_p2_f '$_p2_cur' -> 0"
          IPV6_CHANGED=1
        else
          log "warn: ipv6 $_p2_if/$_p2_f '$_p2_cur' -> '$_p2_new' (write failed)"
        fi
      fi
    done
  done
  return 0
}

# 删除指定接口上的 fec0 地址/路由与 proto ra 默认路由（保留 fe80:: 和 IPv4）。
# v1.1 修正：所有判断都限定到当前接口，避免 eth0 循环因 wlan0 的残留路线误报 warn。
apply_ipv6_flush() {
  ip_available || return 0
  for _p2_if in eth0 wlan0; do
    # 1) 清理 site-local（fec0::）地址；保留 fe80:: link-local
    if ip_cmd -6 addr show dev "$_p2_if" 2>/dev/null | grep -q 'fec0:'; then
      ip_cmd -6 addr flush dev "$_p2_if" scope site >/dev/null 2>&1
      if ip_cmd -6 addr show dev "$_p2_if" 2>/dev/null | grep -q 'fec0:'; then
        ip_cmd -6 addr show dev "$_p2_if" 2>/dev/null | \
          awk '$1 == "inet6" { print $2 }' | while IFS= read -r _p2_a; do
            [ -n "$_p2_a" ] || continue
            case "$_p2_a" in
              *fec0:*) ip_cmd -6 addr del "$_p2_a" dev "$_p2_if" >/dev/null 2>&1 ;;
            esac
          done
      fi
      if ip_cmd -6 addr show dev "$_p2_if" 2>/dev/null | grep -q 'fec0:'; then
        log "warn: ipv6 $_p2_if still has fec0 address after flush"
      else
        log "ipv6: flushed fec0 addresses on $_p2_if"
      fi
    fi

    # 2) 删除本接口各路由表里的 fec0::/64
    if ip_cmd -6 route show table all 2>/dev/null | \
       awk -v d="$_p2_if" '$1 == "fec0::/64" && $0 ~ (" dev " d "( |$)") { f=1 } END { exit (f ? 0 : 1) }'; then
      _p2_tables="$(ip_cmd -6 route show table all 2>/dev/null | \
        awk -v d="$_p2_if" '$1 == "fec0::/64" && $0 ~ (" dev " d "( |$)") { for (n=1; n<=NF; n++) if ($n == "table") print $(n+1) }' | \
        awk '!seen[$0]++')"
      for _p2_t in $_p2_tables; do
        ip_cmd -6 route del fec0::/64 dev "$_p2_if" table "$_p2_t" >/dev/null 2>&1
        if ip_cmd -6 route show table "$_p2_t" 2>/dev/null | \
           awk -v d="$_p2_if" '$1 == "fec0::/64" && $0 ~ (" dev " d "( |$)") { f=1 } END { exit (f ? 0 : 1) }'; then
          ip_cmd -6 route del fec0::/64 table "$_p2_t" >/dev/null 2>&1
        fi
      done
      ip_cmd -6 route del fec0::/64 dev "$_p2_if" >/dev/null 2>&1
      if ip_cmd -6 route show table all 2>/dev/null | \
         awk -v d="$_p2_if" '$1 == "fec0::/64" && $0 ~ (" dev " d "( |$)") { f=1 } END { exit (f ? 0 : 1) }'; then
        log "warn: ipv6 $_p2_if still has fec0::/64 route"
      else
        log "ipv6: removed fec0::/64 routes on $_p2_if"
      fi
    fi

    # 3) 删除 RA 默认路由 ::/0 -> fe80::2（proto ra），保留 fe80::/64
    if ip_cmd -6 route show table all 2>/dev/null | \
       awk -v d="$_p2_if" '$1 == "default" && $0 ~ (" dev " d "( |$)") && $0 ~ /proto ra/ { f=1 } END { exit (f ? 0 : 1) }'; then
      _p2_tables="$(ip_cmd -6 route show table all 2>/dev/null | \
        awk -v d="$_p2_if" '$1 == "default" && $0 ~ (" dev " d "( |$)") && $0 ~ /proto ra/ { for (n=1; n<=NF; n++) if ($n == "table") print $(n+1) }' | \
        awk '!seen[$0]++')"
      for _p2_t in $_p2_tables; do
        ip_cmd -6 route del default via fe80::2 dev "$_p2_if" table "$_p2_t" >/dev/null 2>&1
        if ip_cmd -6 route show table "$_p2_t" proto ra 2>/dev/null | \
           awk -v d="$_p2_if" '$1 == "default" && $0 ~ (" dev " d "( |$)") { f=1 } END { exit (f ? 0 : 1) }'; then
          ip_cmd -6 route flush table "$_p2_t" proto ra >/dev/null 2>&1
        fi
      done
      ip_cmd -6 route del default via fe80::2 dev "$_p2_if" >/dev/null 2>&1
      if ip_cmd -6 route show table all 2>/dev/null | \
         awk -v d="$_p2_if" '$1 == "default" && $0 ~ (" dev " d "( |$)") && $0 ~ /proto ra/ { f=1 } END { exit (f ? 0 : 1) }'; then
        log "warn: ipv6 $_p2_if still has proto ra default route"
      else
        log "ipv6: removed proto ra default route on $_p2_if"
      fi
    fi
  done
  return 0
}

# 多轮 sysctl+flush：覆盖 boot 时 IpClient/WiFi 在 apply 之后才把 accept_ra 写回 2 的竞态。
stabilize_ipv6() {
  _p2_rounds="${1:-3}"
  _p2_delay="${2:-2}"
  _p2_ri=0
  while [ "$_p2_ri" -lt "$_p2_rounds" ]; do
    apply_ipv6_sysctl
    apply_ipv6_flush
    _p2_ri=$((_p2_ri + 1))
    [ "$_p2_ri" -lt "$_p2_rounds" ] && sleep "$_p2_delay"
  done
  return 0
}

ethernet_is_disabled() {
  dumpsys ethernet 2>/dev/null | grep -q 'Ethernet State: disabled'
}

ethernet_is_enabled() {
  dumpsys ethernet 2>/dev/null | grep -q 'Ethernet State: enabled'
}

ethernet_service_found() {
  service check ethernet 2>/dev/null | grep -q 'Service ethernet: found'
}

# Android 14 的 setEthernetEnabled(false) -> EthernetTracker.untrackFactoryInterfaces()
# -> NetworkInterfaceState.stop() 会 shutdown Ethernet IpClient，从而清掉 eth0 的
# 10.0.2.15/24（QEMU DHCP 地址由 Ethernet IpClient 配置）。因此禁用后需静态补回。
eth0_ipv4_present() {
  ip_cmd -4 addr show dev eth0 2>/dev/null | grep -q 'inet 10\.0\.2\.15/24'
}

ensure_eth0_ipv4() {
  ip_available || return 0
  ethernet_is_disabled || return 0
  if ! ip_cmd link show dev eth0 2>/dev/null | grep -Eq '<[^>]*UP'; then
    ip_cmd link set eth0 up >/dev/null 2>&1
  fi
  eth0_ipv4_present && return 0
  ip_cmd -4 addr add 10.0.2.15/24 dev eth0 >/dev/null 2>&1
  if eth0_ipv4_present; then
    : > "$ETH0_STATIC_FLAG" 2>/dev/null
    log "net: restored eth0 10.0.2.15/24 (static; Ethernet transport disabled)"
  else
    log "warn: net eth0 still missing 10.0.2.15/24"
  fi
  return 0
}

# 模拟器 DHCP 续租偶尔给 wlan0 追加第二个 IPv4（10.0.2.22），只保留一个主地址。
normalize_wlan0_ipv4() {
  ip_available || return 0
  _p2_addrs="$(ip_cmd -4 addr show dev wlan0 2>/dev/null | awk '$1 == "inet" { print $2 }')"
  [ -n "$_p2_addrs" ] || return 0
  _p2_n="$(printf '%s\n' "$_p2_addrs" | grep -c . 2>/dev/null || true)"
  case "$_p2_n" in ''|*[!0-9]*) _p2_n=0 ;; esac
  [ "$_p2_n" -gt 1 ] || return 0
  _p2_keep="$(printf '%s\n' "$_p2_addrs" | awk '$0 == "10.0.2.19/24" { print; exit }')"
  [ -n "$_p2_keep" ] || _p2_keep="$(printf '%s\n' "$_p2_addrs" | head -n 1)"
  for _p2_a in $_p2_addrs; do
    [ "$_p2_a" = "$_p2_keep" ] && continue
    ip_cmd -4 addr del "$_p2_a" dev wlan0 >/dev/null 2>&1
    if ! ip_cmd -4 addr show dev wlan0 2>/dev/null | grep -Fq "inet $_p2_a "; then
      log "net: removed extra wlan0 IPv4 $_p2_a (keep $_p2_keep)"
    fi
  done
  return 0
}

apply_ethernet() {
  _p2_max="${1:-90}"
  if ethernet_is_disabled; then
    return 0
  fi
  _p2_t=0
  while [ "$_p2_t" -lt "$_p2_max" ]; do
    if ethernet_is_disabled; then
      return 0
    fi
    if ethernet_service_found; then
      _p2_out="$(service call ethernet 13 i32 0 2>&1 | tr -d '\r')"
      case "$_p2_out" in
        *Exception*|*Error*|*error*)
          if [ "$_p2_t" -eq 0 ]; then
            log "warn: ethernet call: $_p2_out"
          fi
          ;;
      esac
      if ethernet_is_disabled; then
        log "ethernet: disabled (Ethernet State: disabled, tries=$((_p2_t + 1)))"
        return 0
      fi
    else
      if [ "$_p2_t" -eq 0 ]; then
        log "ethernet: service not registered yet, waiting"
      fi
    fi
    _p2_t=$((_p2_t + 1))
    sleep 1
  done
  if ethernet_is_disabled; then
    return 0
  fi
  log "warn: ethernet still not disabled after ${_p2_max}s"
  return 1
}

start_guard() {
  ensure_state_dir
  if [ -f "$GUARD_PID_FILE" ]; then
    _p2_gp="$(cat "$GUARD_PID_FILE" 2>/dev/null | tr -d ' \r\n')"
    if pid_alive "$_p2_gp"; then
      log "guard: already running pid=$_p2_gp"
      return 0
    fi
  fi
  sh "$MODDIR/guard.sh" </dev/null >/dev/null 2>&1 &
  _p2_gp=$!
  printf '%s\n' "$_p2_gp" > "$GUARD_PID_FILE" 2>/dev/null
  log "guard: started pid=$_p2_gp"
  return 0
}

stop_guard() {
  if [ -f "$GUARD_PID_FILE" ]; then
    _p2_gp="$(cat "$GUARD_PID_FILE" 2>/dev/null | tr -d ' \r\n')"
    if pid_alive "$_p2_gp"; then
      kill_pid "$_p2_gp" ""
      _p2_n=0
      while [ "$_p2_n" -lt 5 ] && pid_alive "$_p2_gp"; do
        sleep 1
        _p2_n=$((_p2_n + 1))
      done
      if pid_alive "$_p2_gp"; then
        kill_pid "$_p2_gp" 9
      fi
      log "guard: stopped pid=$_p2_gp"
    fi
    rm -f "$GUARD_PID_FILE" 2>/dev/null
  fi
  return 0
}
