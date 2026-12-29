#!/system/bin/sh
# Magisk late_start service：等待系统启动完成后应用 P2 网络痕迹治理。
# 说明：
#  - settings 需 system_server/settings provider 就绪；ethernet binder 服务就绪较晚，
#    apply.sh 内 apply_ethernet 会重试（service call ethernet 13 i32 0 = setEthernetEnabled(false)）。
#  - 若 rollback.sh 写入了 rolled_back 标记，则本次开机跳过（尊重回滚）。
#  - 启用后台 guard.sh，低频纠正 WiFi 重连/框架重启导致的 accept_ra 复位、fe0 复现等。

case "$0" in
  */*) MODDIR="${0%/*}" ;;
  *) MODDIR="$(pwd)" ;;
esac
[ -f "$MODDIR/common.sh" ] || MODDIR=/data/adb/modules/p2net
. "$MODDIR/common.sh"

ensure_state_dir 2>/dev/null
rotate_log 2>/dev/null

if [ -e "$ROLLBACK_FLAG" ]; then
  log "service: rolled_back flag present, skip"
  exit 0
fi

_w=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_w" -lt 300 ]; do
  sleep 1
  _w=$((_w + 1))
done

# 给 ConnectivityService / EthernetTracker / WiFi 关联留出稳定时间
sleep "${P2NET_BOOT_SETTLE:-3}"

if [ -e "$ROLLBACK_FLAG" ]; then
  log "service: rolled_back flag present after boot wait, skip"
  exit 0
fi

log "service: boot_completed=$(getprop sys.boot_completed 2>/dev/null) wait=${_w}s, starting apply"
sh "$MODDIR/apply.sh"
_rc=$?
log "service: apply.sh finished rc=$_rc"
exit 0
