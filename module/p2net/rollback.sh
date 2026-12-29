#!/system/bin/sh
# P2 网络痕迹治理 · 设备侧回滚（恢复 settings / Ethernet / IPv6 sysctl；不依赖 timeout）
# 用法（需 root，建议 su -c）:
#   sh /data/adb/modules/p2net/rollback.sh [--stage lowrisk|ipv6|all]
#       [--dry-run] [--no-flag]
# 说明:
#  - 优先使用 /data/adb/p2net/backup/ 首次基线；无备份时回退 5562 已知基线默认值。
#  - 默认在状态目录写入 rolled_back 标记并停止 guard，让 service.sh 后续开机跳过本模块；
#    重新应用：sh apply.sh （会清除标记并重启 guard）。
#  - --no-flag 不写 rolled_back（仅当前回滚，下次开机仍会应用；guard 已停止，需重启或手动再启）。
#  - IPv6 地址/路由需重连 Wi-Fi 或重启后由 RA 恢复；sysctl 已恢复基线值（accept_ra=2/autoconf=1 及 defrtr/pinfo=1）。
#  - v1.1：若模块曾静态补回 eth0 10.0.2.15/24（eth0_static 标记），先移除以便 Ethernet IpClient DHCP 重新配置，
#    并在启用 Ethernet 后等待 eth0 IPv4 恢复（失败则静态兜底）。
#  - 不改 MAC/serial/hostname；不重启；不部署。

if [ "$(id -u 2>/dev/null)" != "0" ] && command -v su >/dev/null 2>&1 && [ "${P2NET_AS_ROOT:-0}" != "1" ]; then
  case "$0" in
    /*) _p2_self="$0" ;;
    *) _p2_self="$(pwd)/$0" ;;
  esac
  _p2_args=""
  for _p2_a in "$@"; do _p2_args="$_p2_args '$_p2_a'"; done
  P2NET_AS_ROOT=1 exec su -c "P2NET_AS_ROOT=1 /system/bin/sh '$_p2_self' $_p2_args"
fi

case "$0" in
  */*) MODDIR="${0%/*}" ;;
  *) MODDIR="$(pwd)" ;;
esac
[ -f "$MODDIR/common.sh" ] || MODDIR=/data/adb/modules/p2net
. "$MODDIR/common.sh"

STAGE="all"
DRY=0
NO_FLAG=0
while [ $# -gt 0 ]; do
  case "$1" in
    --stage) STAGE="${2:-}"; shift 2 ;;
    --stage=*) STAGE="${1#*=}"; shift ;;
    --dry-run) DRY=1; shift ;;
    --no-flag) NO_FLAG=1; shift ;;
    -h|--help)
      echo "用法: sh rollback.sh [--stage lowrisk|ipv6|all] [--dry-run] [--no-flag]"
      exit 0
      ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done
case "$STAGE" in lowrisk|ipv6|all) ;; *) echo "STAGE 只能是 lowrisk/ipv6/all" >&2; exit 2 ;; esac

ensure_state_dir
log "rollback: start stage=$STAGE dry=$DRY"

if [ "$DRY" = 0 ]; then
  if [ "$NO_FLAG" = 0 ]; then
    printf 'rolled back at %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" > "$ROLLBACK_FLAG" 2>/dev/null
    log "rollback: wrote $ROLLBACK_FLAG"
  fi
  stop_guard
else
  echo "[dry-run] 写 rolled_back 标记（除非 --no-flag）并停止 guard"
fi

restore_key() {
  _p2_key="$1"
  _p2_def="$2"
  _p2_file="$BACKUP_DIR/settings_$_p2_key"
  if [ -f "$_p2_file" ]; then
    _p2_val="$(cat "$_p2_file" 2>/dev/null | tr -d '\r\n')"
    _p2_src="backup"
  else
    _p2_val="$_p2_def"
    _p2_src="default"
  fi
  case "$_p2_val" in
    ''|'null')
      if [ "$DRY" = 1 ]; then
        echo "[dry-run] settings delete global $_p2_key ($_p2_src)"
      else
        settings delete global "$_p2_key" >/dev/null 2>&1
        log "rollback: delete $_p2_key ($_p2_src)"
      fi
      ;;
    *)
      if [ "$DRY" = 1 ]; then
        echo "[dry-run] settings put global $_p2_key '$_p2_val' ($_p2_src)"
      else
        settings put global "$_p2_key" "$_p2_val" >/dev/null 2>&1
        log "rollback: $_p2_key='$_p2_val' ($_p2_src)"
      fi
      ;;
  esac
}

# ---- 恢复 guest 全局代理 / data_roaming（P0，lowrisk/ipv6/all 都执行）----
restore_key http_proxy "10.0.2.2:1082"
restore_key global_http_proxy_host "10.0.2.2"
restore_key global_http_proxy_port "1082"
restore_key global_http_proxy_exclusion_list ""
restore_key global_proxy_pac_url ""
restore_key data_roaming "1"

# ---- 恢复 EthernetTracker 上报（setEthernetEnabled(true) = transaction 13）----
if [ "$DRY" = 1 ]; then
  echo "[dry-run] 若有 eth0_static 标记：先 ip -4 addr del 10.0.2.15/24 dev eth0，再 service call ethernet 13 i32 1"
else
  if [ -f "$ETH0_STATIC_FLAG" ]; then
    ip_cmd -4 addr del 10.0.2.15/24 dev eth0 >/dev/null 2>&1
    rm -f "$ETH0_STATIC_FLAG" 2>/dev/null
    log "rollback: removed p2net static eth0 10.0.2.15/24 before enabling Ethernet DHCP"
  fi
  if ethernet_is_enabled; then
    log "rollback: ethernet already enabled"
  else
    _p2_i=0
    while [ "$_p2_i" -lt 10 ]; do
      if ethernet_is_enabled; then
        break
      fi
      service call ethernet 13 i32 1 >/dev/null 2>&1
      _p2_i=$((_p2_i + 1))
      sleep 1
    done
    if ethernet_is_enabled; then
      log "rollback: Ethernet State enabled"
    else
      log "warn: ethernet not enabled after retries"
    fi
  fi
  _p2_i=0
  while [ "$_p2_i" -lt 15 ]; do
    if dumpsys connectivity 2>/dev/null | grep -q 'ni{Ethernet'; then
      break
    fi
    _p2_i=$((_p2_i + 1))
    sleep 1
  done
  if dumpsys connectivity 2>/dev/null | grep -q 'ni{Ethernet'; then
    log "rollback: ETHERNET NetworkAgent present"
  else
    log "warn: ETHERNET NetworkAgent not seen yet (may recover later)"
  fi
  # 等待 Ethernet IpClient 通过 DHCP 重新拿到 10.0.2.15/24；超时则静态兜底以满足 baseline 不变量
  _p2_i=0
  while [ "$_p2_i" -lt 20 ]; do
    if ip_cmd -4 addr show dev eth0 2>/dev/null | grep -q 'inet 10\.0\.2\.15/24'; then
      break
    fi
    _p2_i=$((_p2_i + 1))
    sleep 1
  done
  if ip_cmd -4 addr show dev eth0 2>/dev/null | grep -q 'inet 10\.0\.2\.15/24'; then
    log "rollback: eth0 10.0.2.15/24 restored"
  else
    ip_cmd -4 addr add 10.0.2.15/24 dev eth0 >/dev/null 2>&1
    log "warn: eth0 DHCP did not restore 10.0.2.15/24; re-added static"
  fi
fi

# ---- 恢复 IPv6 sysctl（ipv6/all）----
if [ "$STAGE" = ipv6 ] || [ "$STAGE" = all ]; then
  for _p2_if in eth0 wlan0; do
    _p2_dir="$IPV6_CONF_DIR/$_p2_if"
    [ -d "$_p2_dir" ] || continue
    for _p2_f in $IPV6_KEYS; do
      [ -e "$_p2_dir/$_p2_f" ] || continue
      case "$_p2_f" in
        accept_ra) _p2_def=2 ;;
        autoconf) _p2_def=1 ;;
        *) _p2_def=1 ;;
      esac
      _p2_val=""
      if [ -f "$BACKUP_DIR/ipv6_${_p2_if}_${_p2_f}" ]; then
        _p2_val="$(cat "$BACKUP_DIR/ipv6_${_p2_if}_${_p2_f}" 2>/dev/null | tr -d ' \r\n')"
      fi
      case "$_p2_val" in ''|*[!0-9]*) _p2_val="$_p2_def" ;; esac
      if [ "$DRY" = 1 ]; then
        echo "[dry-run] echo $_p2_val > $_p2_dir/$_p2_f"
      else
        write_sysctl "$_p2_dir/$_p2_f" "$_p2_val"
        _p2_now="$(read_sysctl "$_p2_dir/$_p2_f" | tr -d ' \r\n')"
        if [ "$_p2_now" = "$_p2_val" ]; then
          log "rollback: ipv6 $_p2_if/$_p2_f=$_p2_val"
        else
          log "warn: rollback ipv6 $_p2_if/$_p2_f now=$_p2_now (want $_p2_val)"
        fi
      fi
    done
  done
  if [ "$DRY" = 0 ]; then
    log "rollback: 注：fec0:: 地址/路由需重连 Wi-Fi 或重启后由 RA 恢复"
  fi
fi

if [ "$DRY" = 0 ]; then
  log "rollback: done stage=$STAGE; 校验: sh $MODDIR/verify.sh --expect baseline"
fi
exit 0
