#!/system/bin/sh
# Magisk post-fs-data：尽早关闭 eth0/wlan0 的 IPv6 RA/autoconf，清理 fec0::
# 注意：post-fs-data 阶段无 settings/system_server，只做 sysctl + 地址清理；
# 不改 MAC/serial/hostname（沿用现有 xhs_disguise 设计），不 down eth0。
# post-fs-data 只能做 best-effort：framework/IpClient 之后仍可能把 wlan0 accept_ra 写回 2，
# 真正的稳定由 apply.sh 的多轮 stabilize + guard.sh 纠偏完成。

case "$0" in
  */*) MODDIR="${0%/*}" ;;
  *) MODDIR="$(pwd)" ;;
esac
[ -f "$MODDIR/common.sh" ] || MODDIR=/data/adb/modules/p2net
. "$MODDIR/common.sh"

ensure_state_dir 2>/dev/null
rotate_log 2>/dev/null

if [ -e "$ROLLBACK_FLAG" ]; then
  exit 0
fi

_stage="$(get_stage)"
log "post-fs-data: start stage=$_stage"

case "$_stage" in
  ipv6|all)
    apply_ipv6_sysctl
    apply_ipv6_flush
    ;;
  lowrisk)
    ;;
esac

log "post-fs-data: done stage=$_stage"
exit 0
