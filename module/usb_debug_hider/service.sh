#!/system/bin/sh
# usb_debug_hider v1.2: settings already have adb_enabled=0 and
# development_settings_enabled=0, so detector apps see no debugging.
# Keep adbd running so adb shell stays usable.
MODDIR=${0%/*}
LOG=/data/local/tmp/usb_debug_hider.log
(
  i=0
  until [ "$(getprop sys.boot_completed)" = "1" ] || [ $i -ge 180 ]; do
    sleep 1; i=$((i+1))
  done
  sleep 4
  echo "service start $(date) boot=$(getprop sys.boot_completed) adb=$(settings get global adb_enabled) dev=$(settings get global development_settings_enabled)" >> "$LOG"
  n=0
  while [ $n -lt 60 ]; do
    if [ "$(getprop init.svc.adbd)" != "running" ]; then
      setprop ctl.start adbd
      echo "started adbd n=$n $(date) adbd=$(getprop init.svc.adbd)" >> "$LOG"
    fi
    n=$((n+1))
    sleep 2
  done
  echo "watchdog done $(date) adbd=$(getprop init.svc.adbd)" >> "$LOG"
) &
