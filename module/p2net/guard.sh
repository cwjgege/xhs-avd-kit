#!/system/bin/sh
# 低频守护：保持 P0/P1 状态。检测 rollback 标记 / 模块目录消失即退出。
# 仅做幂等检查；只在需要时修改并写日志。
# v1.1：默认首轮 2s、之后每 10s；纠正 wlan0 accept_ra 被 IpClient 重置、fec0/RA 路由、
#       eth0 静态 IPv4 丢失、wlan0 多余 IPv4；发现 IPv6 sysctl 有写入时 1s 后再补一轮 flush。
# 可通过环境变量覆盖（调试）：P2NET_GUARD_INITIAL / P2NET_GUARD_INTERVAL。

case "$0" in
  */*) MODDIR="${0%/*}" ;;
  *) MODDIR="$(pwd)" ;;
esac
[ -f "$MODDIR/common.sh" ] || MODDIR=/data/adb/modules/p2net
. "$MODDIR/common.sh"

cleanup_guard() {
  if [ -f "$GUARD_PID_FILE" ]; then
    _p2_p="$(cat "$GUARD_PID_FILE" 2>/dev/null | tr -d ' \r\n')"
    if [ -z "$_p2_p" ] || [ "$_p2_p" = "$$" ]; then
      rm -f "$GUARD_PID_FILE" 2>/dev/null
    fi
  fi
}
trap 'cleanup_guard' 0
trap 'exit 0' TERM INT

log "guard: loop start pid=$$ stage=$(get_stage) initial=${P2NET_GUARD_INITIAL:-2}s interval=${P2NET_GUARD_INTERVAL:-10}s"
sleep "${P2NET_GUARD_INITIAL:-2}"

while :; do
  if [ -e "$ROLLBACK_FLAG" ]; then
    log "guard: rolled_back flag found, exiting"
    exit 0
  fi
  if [ ! -d "$MODDIR" ] || [ ! -f "$MODDIR/guard.sh" ]; then
    exit 0
  fi

  _stage="$(get_stage)"
  apply_proxy
  apply_roaming
  if ! ethernet_is_disabled; then
    apply_ethernet 15 || true
  fi
  ensure_eth0_ipv4
  normalize_wlan0_ipv4
  case "$_stage" in
    ipv6|all)
      apply_ipv6_sysctl
      apply_ipv6_flush
      if [ "${IPV6_CHANGED:-0}" = 1 ]; then
        sleep 1
        apply_ipv6_sysctl
        apply_ipv6_flush
      fi
      ensure_eth0_ipv4
      ;;
  esac

  sleep "${P2NET_GUARD_INTERVAL:-10}"
done
