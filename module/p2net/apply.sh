#!/system/bin/sh
# 应用 P2 网络痕迹治理（可手动执行，幂等；Magisk service.sh 开机调用）
# 用法（需 root）:
#   sh /data/adb/modules/p2net/apply.sh [--stage lowrisk|ipv6|all] [--no-guard]
# 说明:
#   lowrisk = P0：清 guest 全局代理 + data_roaming=0 + 关闭 Ethernet transport + 恢复 eth0 IPv4
#   ipv6    = lowrisk + eth0/wlan0 IPv6 sysctl(0) + flush fec0:: + wlan0 单 IPv4
#   all     = 同 ipv6（默认；Wi-Fi 5GHz/ax 需 netsimd 启动参数，见 README）
# 不传 --stage 时沿用已保存的 stage（默认 all）；传 --stage 会写回 stage 文件。
# 会清除 rolled_back 标记并启动 guard.sh 守护。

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

STAGE=""
NO_GUARD=0
while [ $# -gt 0 ]; do
  case "$1" in
    --stage)
      STAGE="${2:-}"
      shift 2
      ;;
    --stage=*)
      STAGE="${1#*=}"
      shift
      ;;
    --no-guard)
      NO_GUARD=1
      shift
      ;;
    -h|--help)
      echo "用法: sh apply.sh [--stage lowrisk|ipv6|all] [--no-guard]"
      exit 0
      ;;
    *)
      echo "未知参数: $1" >&2
      exit 2
      ;;
  esac
done

if [ -n "$STAGE" ]; then
  case "$STAGE" in
    lowrisk|ipv6|all) ;;
    *) echo "STAGE 只能是 lowrisk/ipv6/all" >&2; exit 2 ;;
  esac
else
  STAGE="$(get_stage)"
fi

ensure_state_dir
rotate_log
if [ -n "$STAGE" ]; then
  printf '%s\n' "$STAGE" > "$STAGE_FILE" 2>/dev/null
fi
rm -f "$ROLLBACK_FLAG" 2>/dev/null

log "apply: start stage=$STAGE"
if [ "$P2NET_ROOT" != 1 ]; then
  log "warn: apply.sh 非 root（uid=$(id -u 2>/dev/null)），IPv6/ip 写入可能失败"
fi
ensure_settings_backup
apply_proxy
apply_roaming

case "$STAGE" in
  ipv6|all)
    apply_ipv6_sysctl
    apply_ipv6_flush
    ;;
  lowrisk)
    ;;
esac

RC=0
apply_ethernet 90 || RC=1

# 禁用 EthernetTracker 后 IpClient shutdown 会清掉 eth0 的 DHCP 地址；
# 等 1s 确认 disabled 状态落定并补回 10.0.2.15/24（失败则最多重试 5 轮）。
_p2_i=0
while [ "$_p2_i" -lt 5 ]; do
  ensure_eth0_ipv4
  if ethernet_is_disabled; then
    eth0_ipv4_present && break
  else
    break
  fi
  _p2_i=$((_p2_i + 1))
  sleep 1
done
normalize_wlan0_ipv4

# 覆盖 boot 时 WiFi/IpClient 在 apply 之后才把 wlan0 accept_ra 写回 2、并装回 RA 路由的竞态
case "$STAGE" in
  ipv6|all)
    stabilize_ipv6 3 2
    ensure_eth0_ipv4
    normalize_wlan0_ipv4
    ;;
esac

log "apply: done stage=$STAGE rc=$RC"

if [ "$NO_GUARD" = 0 ]; then
  start_guard
fi
exit "$RC"
