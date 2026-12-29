#!/system/bin/sh
# bootspoof.sh - Magisk module helper to disguise /proc/bootconfig and /proc/cmdline
#
# Goal: after init has consumed the real bootloader bootconfig/cmdline (i.e. in
# post-fs-data or service stage), bind-mount clean Redmi K40S (munch) style files
# over the two procfs files so root/detection tools no longer see qemu/ranchu.
#
# Usage:
#   bootspoof.sh apply [--quiet]
#   bootspoof.sh dry-run [OUTDIR] [--quiet]
#   bootspoof.sh verify [--quiet]
#   bootspoof.sh rollback [--clean] [--quiet]
#   bootspoof.sh status
#   bootspoof.sh --help
#
# Environment:
#   BOOTSPOOF_STAGE_DIR  staging dir (default /data/local/tmp). Files there
#                        survive Zygisk Assistant's DenyList unmounting, unlike
#                        files under /data/adb. Use /data/adb/... only if you
#                        prefer mountinfo hiding over DenyList visibility.
#   BOOTSPOOF_PREFIX     staging filename prefix (default .ig_)
#   BOOTSPOOF_SERIAL     override serialno (otherwise ro.boot.serialno/ro.serialno)
#   BOOTSPOOF_SELINUX_LIVE  1 (default) to allow magiskpolicy --live fallback
#   BOOTSPOOF_QUIET      1 to silence info logs
# Test hooks (normally unset):
#   BOOTSPOOF_BOOTCONFIG_TARGET, BOOTSPOOF_CMDLINE_TARGET, BOOTSPOOF_MOUNTINFO
#
# Exit codes: 0 ok, 1 error. apply failures roll back mounts made in that run.

PATH=${PATH:-/system/bin}:/system_ext/bin:/system/bin:/sbin:/vendor/bin
export PATH
umask 022

STAGE_DIR=${BOOTSPOOF_STAGE_DIR:-/data/local/tmp}
PREFIX=${BOOTSPOOF_PREFIX:-.ig_}
BC_SRC="$STAGE_DIR/${PREFIX}bootconfig"
CMD_SRC="$STAGE_DIR/${PREFIX}cmdline"
BC_TARGET=${BOOTSPOOF_BOOTCONFIG_TARGET:-/proc/bootconfig}
CMD_TARGET=${BOOTSPOOF_CMDLINE_TARGET:-/proc/cmdline}
MOUNTINFO=${BOOTSPOOF_MOUNTINFO:-/proc/self/mountinfo}
QUIET=${BOOTSPOOF_QUIET:-0}

BC_CTX=u:object_r:proc_bootconfig:s0
CMD_CTX=u:object_r:proc_cmdline:s0
BC_GRP=1000   # system
CMD_GRP=1001  # radio

FORBIDDEN_RE='qemu|ranchu|goldfish|virtio|a003600|gltransport|avd_name|ttynull|ttyAMA0|kasan|mac80211_hwsim|8250\.nr_uarts|loop\.max_part|console=0|no_timer_check|skiagl|debug\.sf'
DEFAULT_SERIAL=262DC928FA0EA8
DEFAULT_DIGEST=ebf39c8177b15b0a45006f5916519b28fbd97a4b4e1c6490fd2be0630847c749

GEN_BC=
GEN_CMD=
LIVE_POLICY_DONE=0
LAST_LABEL_BAD=0

log()  { [ "$QUIET" = 1 ] || printf 'bootspoof: %s\n' "$*" >&2; }
warn() { printf 'bootspoof: WARN: %s\n' "$*" >&2; }
die()  { printf 'bootspoof: ERROR: %s\n' "$*" >&2; exit 1; }

cleanup() {
  [ -n "$GEN_BC" ]  && rm -f "$GEN_BC" 2>/dev/null
  [ -n "$GEN_CMD" ] && rm -f "$GEN_CMD" 2>/dev/null
}
trap cleanup EXIT HUP INT TERM

usage() {
  cat <<'EOF'
bootspoof.sh - disguise /proc/bootconfig and /proc/cmdline as Redmi K40S (munch)

  apply            generate clean files, bind-mount over proc targets (idempotent)
  dry-run [DIR]    only write generated bootconfig/cmdline into DIR and validate
  verify           check mounts, content, mode/owner, SELinux label, ro.boot props
  rollback         unmount our bind mounts (loops for stacked mounts)
                   add --clean to also remove staging files
  status           show current mount/content/perm/label state (read-only)

Options: --quiet, --clean, --out DIR (dry-run), --help
Env: BOOTSPOOF_STAGE_DIR=/data/local/tmp BOOTSPOOF_SERIAL=... BOOTSPOOF_SELINUX_LIVE=1
EOF
}

getprop_val() {
  getprop "$1" 2>/dev/null | head -n 1 | tr -d '\r\n'
}

clean_val() { # raw default
  case "$1" in
    ''|*[!A-Za-z0-9._/@:+-]*) printf '%s' "$2" ;;
    *) printf '%s' "$1" ;;
  esac
}

is_emu_val() {
  case "$1" in
    *[Qq][Ee][Mm][Uu]*|*[Rr][Aa][Nn][Cc][Hh][Uu]*|*[Gg][Oo][Ll][Dd][Ff][Ii][Ss][Hh]*|*[Vv][Ii][Rr][Tt][Ii][Oo]*|*[Ee][Mm][Uu][Ll][Aa][Tt][Oo][Rr]*) return 0 ;;
  esac
  return 1
}

label_of() {
  ls -lZ "$1" 2>/dev/null | awk '{print $5}' | head -n 1
}

apply_live_policy() {
  [ "${BOOTSPOOF_SELINUX_LIVE:-1}" = 1 ] || return 1
  [ "$LIVE_POLICY_DONE" = 1 ] && return 0
  LIVE_POLICY_DONE=1
  mp=
  for p in /system_ext/bin/magiskpolicy /debug_ramdisk/magiskpolicy /data/adb/magisk/magiskpolicy; do
    [ -x "$p" ] && { mp="$p"; break; }
  done
  [ -n "$mp" ] || mp="$(command -v magiskpolicy 2>/dev/null)"
  [ -n "$mp" ] || { warn "magiskpolicy not found for live SELinux patch"; return 1; }
  if "$mp" --live \
      'allow proc_bootconfig labeledfs filesystem associate' \
      'allow proc_cmdline labeledfs filesystem associate' \
      'allow proc_bootconfig tmpfs filesystem associate' \
      'allow proc_cmdline tmpfs filesystem associate' \
      'allow magisk proc_bootconfig file { relabelfrom relabelto read write append open getattr setattr }' \
      'allow magisk proc_cmdline file { relabelfrom relabelto read write append open getattr setattr }' \
      >/dev/null 2>&1; then
    log "applied live SELinux associate/relabel rules via $mp"
    return 0
  fi
  warn "magiskpolicy --live failed; install sepolicy.rule and reboot"
  return 1
}

apply_context() { # file context
  command -v chcon >/dev/null 2>&1 || return 0
  cur="$(label_of "$1")"
  [ "$cur" = "$2" ] && return 0
  chcon "$2" "$1" 2>/dev/null && return 0
  apply_live_policy
  chcon "$2" "$1" 2>/dev/null && return 0
  warn "chcon $2 $1 failed (current label '$(label_of "$1")'); add sepolicy.rule or reboot"
  return 1
}

load_values() {
  # serialno: ro.boot.serialno, then ro.serialno, then current bootconfig text
  SER=${BOOTSPOOF_SERIAL:-}
  if [ -z "$SER" ]; then
    SER="$(getprop_val ro.boot.serialno)"
    [ -n "$SER" ] || SER="$(getprop_val ro.serialno)"
  fi
  case "$SER" in
    ''|*[!A-Za-z0-9._-]*)
      SER="$(sed -n 's/^[[:space:]]*androidboot\.serialno[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$BC_TARGET" 2>/dev/null | head -n 1)" ;;
  esac
  case "$SER" in
    ''|*[!A-Za-z0-9._-]*) die "cannot determine serialno (set BOOTSPOOF_SERIAL)" ;;
  esac
  is_emu_val "$SER" && warn "serialno '$SER' looks emulator-like"

  HW="$(clean_val "$(getprop_val ro.boot.hardware)" qcom)"
  is_emu_val "$HW" && HW=qcom

  BD="$(clean_val "$(getprop_val ro.boot.boot_devices)" soc/1d84000.ufshc)"
  case "$BD" in
    ''|*virtio*|*a003600*|*[Qq][Ee][Mm][Uu]*) BD=soc/1d84000.ufshc ;;
  esac

  SKU="$(clean_val "$(getprop_val ro.boot.product.hardware.sku)" munch)"
  is_emu_val "$SKU" && SKU=munch
  HWLEVEL="$(clean_val "$(getprop_val ro.boot.hwlevel)" MP)"
  is_emu_val "$HWLEVEL" && HWLEVEL=MP
  HWC="$(clean_val "$(getprop_val ro.boot.hwc)" CN)"
  is_emu_val "$HWC" && HWC=CN
  HWVERSION="$(clean_val "$(getprop_val ro.boot.hwversion)" F.9.0)"
  is_emu_val "$HWVERSION" && HWVERSION=F.9.0
  BASEBAND="$(clean_val "$(getprop_val ro.boot.baseband)" mdm)"
  is_emu_val "$BASEBAND" && BASEBAND=mdm
  FPSENSOR="$(clean_val "$(getprop_val ro.boot.fpsensor)" goodix)"
  is_emu_val "$FPSENSOR" && FPSENSOR=goodix
  VULKAN="$(clean_val "$(getprop_val ro.boot.hardware.vulkan)" adreno)"
  is_emu_val "$VULKAN" && VULKAN=adreno

  DIGEST="$(getprop_val ro.boot.vbmeta.digest)"
  case "$DIGEST" in
    ''|*[!0-9a-fA-F]*) DIGEST=$DEFAULT_DIGEST ;;
  esac
  [ ${#DIGEST} -eq 64 ] || DIGEST=$DEFAULT_DIGEST
  HASH_ALG="$(clean_val "$(getprop_val ro.boot.vbmeta.hash_alg)" sha256)"
  is_emu_val "$HASH_ALG" && HASH_ALG=sha256
  VBSIZE="$(getprop_val ro.boot.vbmeta.size)"
  case "$VBSIZE" in ''|*[!0-9]*) VBSIZE=6656 ;; esac

  VBS="$(clean_val "$(getprop_val ro.boot.verifiedbootstate)" green)"
  case "$VBS" in green|yellow|orange|red) ;; *) VBS=green ;; esac
  LOCKED="$(clean_val "$(getprop_val ro.boot.flash.locked)" 1)"
  case "$LOCKED" in 0|1) ;; *) LOCKED=1 ;; esac
  DEVSTATE="$(clean_val "$(getprop_val ro.boot.vbmeta.device_state)" locked)"
  case "$DEVSTATE" in locked|unlocked) ;; *) DEVSTATE=locked ;; esac
  VERITY="$(clean_val "$(getprop_val ro.boot.veritymode)" enforcing)"
  case "$VERITY" in enforcing|logging|disabled) ;; *) VERITY=enforcing ;; esac
  AVB_VER="$(clean_val "$(getprop_val ro.boot.avb_version)" 1.1)"
  is_emu_val "$AVB_VER" && AVB_VER=1.1
  VB_AVB_VER="$(clean_val "$(getprop_val ro.boot.vbmeta.avb_version)" 1.0)"
  is_emu_val "$VB_AVB_VER" && VB_AVB_VER=1.0

  # 4KB page format: K40S page size is 4096. Query actual; normalize to 4096.
  ACTUAL_PS="$(getprop_val ro.product.cpu.pagesize.max)"
  if [ "$ACTUAL_PS" != 4096 ]; then
    ACTUAL_PS="$(getconf PAGESIZE 2>/dev/null)"
  fi
  [ "$ACTUAL_PS" = 4096 ] || warn "actual page size '${ACTUAL_PS:-unknown}' is not 4096; emitting K40S 4KB value"
  PAGE_SIZE=4096
}

gen_bootconfig() {
  printf 'androidboot.avb_version = "%s"\n' "$AVB_VER"
  printf 'androidboot.baseband = "%s"\n' "$BASEBAND"
  printf 'androidboot.boot_devices = "%s"\n' "$BD"
  printf 'androidboot.dynamic_partitions = "true"\n'
  printf 'androidboot.flash.locked = "%s"\n' "$LOCKED"
  printf 'androidboot.fpsensor = "%s"\n' "$FPSENSOR"
  printf 'androidboot.hardware = "%s"\n' "$HW"
  printf 'androidboot.hardware.vulkan = "%s"\n' "$VULKAN"
  printf 'androidboot.hwc = "%s"\n' "$HWC"
  printf 'androidboot.hwlevel = "%s"\n' "$HWLEVEL"
  printf 'androidboot.hwversion = "%s"\n' "$HWVERSION"
  printf 'androidboot.mode = "normal"\n'
  printf 'androidboot.page_size = "%s"\n' "$PAGE_SIZE"
  printf 'androidboot.product.hardware.sku = "%s"\n' "$SKU"
  printf 'androidboot.serialno = "%s"\n' "$SER"
  printf 'androidboot.vbmeta.avb_version = "%s"\n' "$VB_AVB_VER"
  printf 'androidboot.vbmeta.device_state = "%s"\n' "$DEVSTATE"
  printf 'androidboot.vbmeta.digest = "%s"\n' "$DIGEST"
  printf 'androidboot.vbmeta.hash_alg = "%s"\n' "$HASH_ALG"
  printf 'androidboot.vbmeta.size = "%s"\n' "$VBSIZE"
  printf 'androidboot.verifiedbootstate = "%s"\n' "$VBS"
  printf 'androidboot.veritymode = "%s"\n' "$VERITY"
}

gen_cmdline() {
  printf 'console=ttyMSM0,115200n8 earlycon=msm_geni_serial,0xa90000'
  printf ' androidboot.hardware=%s' "$HW"
  printf ' androidboot.boot_devices=%s' "$BD"
  printf ' androidboot.serialno=%s' "$SER"
  printf ' androidboot.hwlevel=%s' "$HWLEVEL"
  printf ' androidboot.hwc=%s' "$HWC"
  printf ' androidboot.hwversion=%s' "$HWVERSION"
  printf ' androidboot.product.hardware.sku=%s' "$SKU"
  printf ' androidboot.baseband=%s' "$BASEBAND"
  printf ' androidboot.fpsensor=%s' "$FPSENSOR"
  printf ' androidboot.hardware.vulkan=%s' "$VULKAN"
  printf ' androidboot.verifiedbootstate=%s' "$VBS"
  printf ' androidboot.flash.locked=%s' "$LOCKED"
  printf ' androidboot.vbmeta.device_state=%s' "$DEVSTATE"
  printf ' androidboot.vbmeta.digest=%s' "$DIGEST"
  printf ' androidboot.vbmeta.hash_alg=%s' "$HASH_ALG"
  printf ' androidboot.vbmeta.size=%s' "$VBSIZE"
  printf ' androidboot.avb_version=%s' "$AVB_VER"
  printf ' androidboot.vbmeta.avb_version=%s' "$VB_AVB_VER"
  printf ' androidboot.veritymode=%s' "$VERITY"
  printf ' androidboot.dynamic_partitions=true'
  printf ' androidboot.page_size=%s' "$PAGE_SIZE"
  printf ' buildvariant=user\n'
}

validate_outputs() { # bcfile cmdfile
  vb="$1"; vc="$2"
  [ -s "$vb" ] || { warn "generated bootconfig is empty"; return 1; }
  [ -s "$vc" ] || { warn "generated cmdline is empty"; return 1; }

  bad="$(grep -Ev '^[A-Za-z0-9_.-]+ = "[^"]*"$' "$vb" 2>/dev/null | head -n 1)"
  [ -z "$bad" ] || { warn "invalid bootconfig line: $bad"; return 1; }

  if grep -E -i -q "$FORBIDDEN_RE" "$vb" "$vc" 2>/dev/null; then
    hits="$(grep -E -i -n "$FORBIDDEN_RE" "$vb" "$vc" 2>/dev/null | head -n 3)"
    warn "emulator token remains: $hits"
    return 1
  fi

  for key in androidboot.hardware androidboot.product.hardware.sku androidboot.hwlevel \
             androidboot.hwc androidboot.serialno androidboot.boot_devices \
             androidboot.vbmeta.digest androidboot.verifiedbootstate \
             androidboot.flash.locked androidboot.vbmeta.device_state \
             androidboot.avb_version androidboot.page_size; do
    grep -q "^$key = \"" "$vb" 2>/dev/null || { warn "missing bootconfig key: $key"; return 1; }
  done
  grep -q "^androidboot.serialno = \"$SER\"$" "$vb" 2>/dev/null || { warn "serialno not in bootconfig"; return 1; }
  grep -q "androidboot.serialno=$SER" "$vc" 2>/dev/null || { warn "serialno not in cmdline"; return 1; }
  grep -q '^androidboot.page_size = "4096"$' "$vb" 2>/dev/null || { warn "page_size 4096 missing"; return 1; }

  lines="$(wc -l < "$vc" 2>/dev/null | tr -d ' ')"
  [ "$lines" = 1 ] || { warn "cmdline must be one line (got $lines)"; return 1; }
  case "$(cat "$vc" 2>/dev/null)" in
    console=ttyMSM0,115200n8*) ;;
    *) warn "cmdline does not start with K40S console"; return 1 ;;
  esac
  return 0
}

have_mount() { # target
  [ -r "$MOUNTINFO" ] || return 1
  awk -v t="$1" '$5 == t { found = 1 } END { exit(found ? 0 : 1) }' "$MOUNTINFO" 2>/dev/null
}

mount_bind() { # src target
  command -v mount >/dev/null 2>&1 || return 1
  mount --bind "$1" "$2" 2>/dev/null
}

write_stage_file() { # genfile dst context group
  gfile="$1"; dst="$2"; ctx="$3"; grp="$4"
  mkdir -p "$STAGE_DIR" 2>/dev/null || { warn "cannot create $STAGE_DIR"; return 1; }
  tmp="$dst.new.$$"
  if ! cat "$gfile" > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; warn "cannot write $tmp"; return 1
  fi
  if [ -e "$dst" ]; then
    if cmp -s "$gfile" "$dst" 2>/dev/null; then
      rm -f "$tmp"
    else
      # Update in place so an existing bind mount immediately sees new content.
      # Temporarily relax mode so non-root dry tests can overwrite 0440 files too.
      chmod 0640 "$dst" 2>/dev/null
      if ! cat "$tmp" > "$dst" 2>/dev/null; then
        chmod 0440 "$dst" 2>/dev/null
        rm -f "$tmp"; warn "cannot update $dst"; return 1
      fi
      rm -f "$tmp"
    fi
  else
    mv -f "$tmp" "$dst" 2>/dev/null || { rm -f "$tmp"; warn "cannot create $dst"; return 1; }
  fi
  chmod 0440 "$dst" 2>/dev/null || warn "chmod 0440 $dst failed"
  if ! chown 0:"$grp" "$dst" 2>/dev/null; then
    [ "$(id -u 2>/dev/null)" = 0 ] && warn "chown 0:$grp $dst failed"
  fi
  apply_context "$dst" "$ctx" || true
  return 0
}

check_attrs() { # path context group
  path="$1"; ctx="$2"; grp="$3"
  if [ "$(id -u 2>/dev/null)" = 0 ]; then
    line="$(ls -l "$path" 2>/dev/null | head -n 1)"
    perm="$(printf '%s\n' "$line" | awk '{print $1}')"
    own="$(printf '%s\n' "$line" | awk '{print $3}')"
    grpn="$(printf '%s\n' "$line" | awk '{print $4}')"
    wantgrp=radio; [ "$grp" = 1000 ] && wantgrp=system
    case "$perm" in -r--r-----) ;; *) warn "$path mode '$perm' != 0440"; return 1 ;; esac
    case "$own" in root|0) ;; *) warn "$path owner '$own' != root"; return 1 ;; esac
    case "$grpn" in "$grp"|"$wantgrp") ;; *) warn "$path group '$grpn' != $wantgrp"; return 1 ;; esac
  fi
  if command -v chcon >/dev/null 2>&1; then
    lbl="$(label_of "$path")"
    if [ "$lbl" != "$ctx" ]; then
      warn "$path SELinux label '$lbl' != $ctx"
      LAST_LABEL_BAD=1
      return 0
    fi
  fi
  return 0
}

do_dryrun() { # outdir
  load_values
  out="$1"
  if [ -z "$out" ]; then
    out="${TMPDIR:-/data/local/tmp}/p1boot_dryrun"
  fi
  mkdir -p "$out" 2>/dev/null || { out="./p1boot_dryrun"; mkdir -p "$out" 2>/dev/null || die "cannot create dry-run dir"; }
  gen_bootconfig > "$out/bootconfig" 2>/dev/null || die "cannot write $out/bootconfig"
  gen_cmdline > "$out/cmdline" 2>/dev/null || die "cannot write $out/cmdline"
  validate_outputs "$out/bootconfig" "$out/cmdline" || exit 1
  log "dry-run OK: $out/bootconfig ($(wc -c < "$out/bootconfig" | tr -d ' ') bytes), $out/cmdline ($(wc -c < "$out/cmdline" | tr -d ' ') bytes)"
  log "serial=$SER hardware=$HW sku=$SKU boot_devices=$BD page_size=$PAGE_SIZE"
  if [ "$QUIET" != 1 ]; then
    printf '%s\n' "--- $out/bootconfig ---"
    cat "$out/bootconfig"
    printf '%s\n' "--- $out/cmdline ---"
    cat "$out/cmdline"
  fi
}

do_apply() {
  load_values
  mkdir -p "$STAGE_DIR" 2>/dev/null || die "cannot create staging dir $STAGE_DIR"
  GEN_BC="$STAGE_DIR/${PREFIX}bootconfig.gen.$$"
  GEN_CMD="$STAGE_DIR/${PREFIX}cmdline.gen.$$"
  gen_bootconfig > "$GEN_BC" 2>/dev/null || die "cannot write $GEN_BC"
  gen_cmdline > "$GEN_CMD" 2>/dev/null || die "cannot write $GEN_CMD"
  if ! validate_outputs "$GEN_BC" "$GEN_CMD"; then
    rm -f "$GEN_BC" "$GEN_CMD"; GEN_BC=; GEN_CMD=
    exit 1
  fi
  write_stage_file "$GEN_BC" "$BC_SRC" "$BC_CTX" "$BC_GRP" || { rm -f "$GEN_BC" "$GEN_CMD"; GEN_BC=; GEN_CMD=; exit 1; }
  write_stage_file "$GEN_CMD" "$CMD_SRC" "$CMD_CTX" "$CMD_GRP" || { rm -f "$GEN_BC" "$GEN_CMD"; GEN_BC=; GEN_CMD=; exit 1; }
  rm -f "$GEN_BC" "$GEN_CMD"; GEN_BC=; GEN_CMD=

  NEW_BC=0; NEW_CMD=0

  # Target bootconfig
  if have_mount "$BC_TARGET"; then
    if ! cmp -s "$BC_SRC" "$BC_TARGET" 2>/dev/null; then
      if mount_bind "$BC_SRC" "$BC_TARGET"; then NEW_BC=1; else
        warn "mount --bind failed for $BC_TARGET"; exit 1
      fi
    fi
  else
    if mount_bind "$BC_SRC" "$BC_TARGET"; then
      NEW_BC=1
    else
      warn "mount --bind $BC_SRC $BC_TARGET failed"
      exit 1
    fi
  fi

  # Target cmdline; on failure roll back a freshly made bootconfig mount
  if have_mount "$CMD_TARGET"; then
    if ! cmp -s "$CMD_SRC" "$CMD_TARGET" 2>/dev/null; then
      if ! mount_bind "$CMD_SRC" "$CMD_TARGET"; then
        warn "mount --bind failed for $CMD_TARGET"
        [ "$NEW_BC" = 1 ] && umount "$BC_TARGET" 2>/dev/null
        exit 1
      fi
      NEW_CMD=1
    fi
  else
    if mount_bind "$CMD_SRC" "$CMD_TARGET"; then
      NEW_CMD=1
    else
      warn "mount --bind $CMD_SRC $CMD_TARGET failed"
      [ "$NEW_BC" = 1 ] && umount "$BC_TARGET" 2>/dev/null
      exit 1
    fi
  fi

  LAST_LABEL_BAD=0
  ok=1
  verify_target_apply "$BC_SRC" "$BC_TARGET" "$BC_CTX" "$BC_GRP" || ok=0
  verify_target_apply "$CMD_SRC" "$CMD_TARGET" "$CMD_CTX" "$CMD_GRP" || ok=0

  if [ "$ok" != 1 ]; then
    warn "post-mount verification failed; rolling back newly created mounts"
    if [ "$NEW_CMD" = 1 ] && have_mount "$CMD_TARGET"; then umount "$CMD_TARGET" 2>/dev/null; fi
    if [ "$NEW_BC" = 1 ] && have_mount "$BC_TARGET"; then umount "$BC_TARGET" 2>/dev/null; fi
    exit 1
  fi

  if [ "$LAST_LABEL_BAD" = 1 ]; then
    warn "content/mode/owner installed, but SELinux label is not preserved yet; install sepolicy.rule and reboot (or check magiskpolicy)"
  fi
  log "installed: $BC_TARGET <- $BC_SRC ; $CMD_TARGET <- $CMD_SRC"
}

verify_target_apply() { # src target ctx grp
  s="$1"; t="$2"; c="$3"; g="$4"
  if ! have_mount "$t"; then warn "$t is not bind-mounted"; return 1; fi
  if ! cmp -s "$s" "$t" 2>/dev/null; then warn "$t content differs from $s"; return 1; fi
  check_attrs "$t" "$c" "$g" || return 1
  return 0
}

rollback_one() { # target
  t="$1"; i=0
  while have_mount "$t" && [ "$i" -lt 8 ]; do
    umount "$t" 2>/dev/null || break
    i=$((i + 1))
  done
  if have_mount "$t"; then
    warn "still mounted after $i umount attempt(s): $t"
    return 1
  fi
  return 0
}

do_rollback() {
  rc=0
  rollback_one "$BC_TARGET" || rc=1
  rollback_one "$CMD_TARGET" || rc=1
  if [ "$CLEAN" = 1 ]; then
    if have_mount "$BC_TARGET" || have_mount "$CMD_TARGET"; then
      warn "skip removing staging files while target still mounted"
    else
      rm -f "$BC_SRC" "$CMD_SRC" "$STAGE_DIR/${PREFIX}bootconfig.gen."* "$STAGE_DIR/${PREFIX}cmdline.gen."* 2>/dev/null
    fi
  fi
  [ "$rc" = 0 ] && log "rolled back (restored original proc files)"
  exit "$rc"
}

do_verify() {
  load_values
  fail=0
  LAST_LABEL_BAD=0
  exp_bc="$(gen_bootconfig)"
  exp_cmd="$(gen_cmdline)"

  verify_one() { # target expected context group
    vt="$1"; vexp="$2"; vc="$3"; vg="$4"; vbad=0
    if ! have_mount "$vt"; then warn "$vt not bind-mounted"; return 1; fi
    actual="$(cat "$vt" 2>/dev/null)"
    if [ "$actual" != "$vexp" ]; then warn "$vt content mismatch"; vbad=1; fi
    if printf '%s\n' "$actual" | grep -E -i -q "$FORBIDDEN_RE"; then
      warn "$vt still contains emulator tokens"; vbad=1
    fi
    check_attrs "$vt" "$vc" "$vg" || vbad=1
    return "$vbad"
  }
  verify_one "$BC_TARGET" "$exp_bc" "$BC_CTX" "$BC_GRP" || fail=1
  verify_one "$CMD_TARGET" "$exp_cmd" "$CMD_CTX" "$CMD_GRP" || fail=1

  if [ -f "$BC_SRC" ]; then check_attrs "$BC_SRC" "$BC_CTX" "$BC_GRP" || fail=1; else warn "missing staging $BC_SRC"; fail=1; fi
  if [ -f "$CMD_SRC" ]; then check_attrs "$CMD_SRC" "$CMD_CTX" "$CMD_GRP" || fail=1; else warn "missing staging $CMD_SRC"; fail=1; fi

  if command -v getprop >/dev/null 2>&1; then
    badprops="$(getprop 2>/dev/null | grep -E -i '^\[ro\.boot\..*\].*(qemu|ranchu|goldfish|virtio)' | head -n 5)"
    if [ -n "$badprops" ]; then
      warn "ro.boot.* still exposing emulator markers: $badprops"
      fail=1
    fi
  fi

  if [ "$LAST_LABEL_BAD" = 1 ]; then
    warn "SELinux label check failed; install sepolicy.rule (module root) and reboot once, or use apply (live fallback)"
    fail=1
  fi
  [ "$fail" = 0 ] && log "verify OK: bootconfig/cmdline clean; mounts/mode/labels OK"
  exit "$fail"
}

do_status() {
  printf 'stage dir: %s (bootconfig=%s, cmdline=%s)\n' "$STAGE_DIR" "$BC_SRC" "$CMD_SRC"
  for t in "$BC_TARGET" "$CMD_TARGET"; do
    if have_mount "$t"; then m="bind-mounted"; else m="original proc"; fi
    printf '\n== %s [%s] ==\n' "$t" "$m"
    ls -lZ "$t" 2>/dev/null || ls -l "$t" 2>/dev/null
    cat "$t" 2>/dev/null | head -n 40
    printf '\n'
  done
  if command -v getprop >/dev/null 2>&1; then
    printf '== suspect ro.boot.* ==\n'
    getprop 2>/dev/null | grep -E -i '^\[ro\.boot\..*\].*(qemu|ranchu|goldfish|virtio)' | head -n 20
    printf '== suspect other props ==\n'
    getprop 2>/dev/null | grep -E -i 'qemu|ranchu|goldfish|virtio' | head -n 20
  fi
}

# ---- main ----
ACTION=${1:-apply}
[ $# -gt 0 ] && shift
OUT_DIR=
CLEAN=0
while [ $# -gt 0 ]; do
  case "$1" in
    -q|--quiet) QUIET=1 ;;
    --clean) CLEAN=1 ;;
    -o|--out) shift; [ $# -gt 0 ] || die "--out requires DIR"; OUT_DIR=$1 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) die "unknown option: $1 (try --help)" ;;
    *) [ -z "$OUT_DIR" ] && OUT_DIR="$1" || die "unexpected argument: $1" ;;
  esac
  shift
done

case "$ACTION" in
  apply)    do_apply ;;
  dry-run)  do_dryrun "$OUT_DIR" ;;
  verify)   do_verify ;;
  rollback) do_rollback ;;
  status)   do_status ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 1 ;;
esac
