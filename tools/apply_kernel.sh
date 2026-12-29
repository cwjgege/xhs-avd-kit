#!/usr/bin/env bash
# Deploy the K40S-style 4.19.157-perf+ kernel-ranchu into an AVD's
# sysdir_fixed/kernel-ranchu WITHOUT touching the shared SDK system image.
#
# Usage:
#   /tmp/p1kernel/apply_kernel.sh                 # dry-run: print plan only
#   /tmp/p1kernel/apply_kernel.sh --apply         # backup + atomic replace
#   /tmp/p1kernel/apply_kernel.sh --rollback      # restore original symlink/file
#
# Options:
#   --sysdir DIR       sysdir_fixed directory (default: $AVD_SYSDIR or ~/.android/avd/rooted_xhs.avd/sysdir_fixed)
#   --backup-dir DIR   backup/manifest directory (default: <tools>/backup or $KERNEL_BACKUP_DIR)
#   --src FILE         patched kernel (default: <tools>/kernel-ranchu or $KERNEL_SRC)
#   --sha-file FILE    expected sha256 file (default: <tools>/kernel-ranchu.sha256 or $KERNEL_SHA_FILE)
#
# Behaviour:
#   The SDK system-image kernel-ranchu is a symbolic link target.  Replacing
#   the symlink entry itself with a regular file keeps the shared SDK file
#   untouched for all other AVDs (5554/5562).  Replacement is done by copying
#   to a temp file in sysdir_fixed and rename(2)-ing it over kernel-ranchu,
#   which is atomic.  --rollback recreates the original symlink (or copies
#   back the backed-up regular file).
#
# IMPORTANT: after --apply you must COLD-RESTART the emulator process
# (not `adb reboot`): qemu loads the kernel only at process start.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="${KERNEL_SRC:-$SCRIPT_DIR/kernel-ranchu}"
SHA_FILE="${KERNEL_SHA_FILE:-$SCRIPT_DIR/kernel-ranchu.sha256}"
DEFAULT_SYSDIR="${AVD_SYSDIR:-$HOME/.android/avd/rooted_xhs.avd/sysdir_fixed}"
SYSDIR="$DEFAULT_SYSDIR"
BACKUP_DIR="${KERNEL_BACKUP_DIR:-$SCRIPT_DIR/backup}"
MODE="dry-run"

usage() {
  sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --apply) MODE="apply"; shift ;;
    --rollback) MODE="rollback"; shift ;;
    --dry-run) MODE="dry-run"; shift ;;
    --sysdir) SYSDIR="${2:?--sysdir needs a path}"; shift 2 ;;
    --backup-dir) BACKUP_DIR="${2:?--backup-dir needs a path}"; shift 2 ;;
    --src) SRC="${2:?--src needs a path}"; shift 2 ;;
    --sha-file) SHA_FILE="${2:?--sha-file needs a path}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

TARGET="$SYSDIR/kernel-ranchu"

sha_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

die() { echo "ERROR: $*" >&2; exit 1; }

expected_sha=""
if [ -f "$SHA_FILE" ]; then
  expected_sha="$(awk '{print $1}' "$SHA_FILE" | head -n1)"
fi

# Resolve symlink chain to the actual content file (read-only).
resolve_target_file() {
  local p="$1" link
  local hops=0
  while [ -L "$p" ]; do
    hops=$((hops + 1))
    [ "$hops" -le 16 ] || die "too many symlink hops for $p"
    link="$(readlink "$p")"
    case "$link" in
      /*) p="$link" ;;
      *) p="$(dirname "$p")/$link" ;;
    esac
  done
  printf '%s\n' "$p"
}

# ------------------------------- rollback --------------------------------
if [ "$MODE" = "rollback" ]; then
  [ -d "$SYSDIR" ] || die "sysdir_fixed not found: $SYSDIR"
  if [ -f "$BACKUP_DIR/original_is_symlink" ]; then
    orig_link="$(cat "$BACKUP_DIR/original_symlink_target.txt")"
    [ -e "$orig_link" ] || die "original symlink target missing: $orig_link"
    tmp_link="$SYSDIR/.kernel-ranchu.rollback.$$"
    rm -f "$tmp_link"
    ln -s "$orig_link" "$tmp_link"
    mv -f "$tmp_link" "$TARGET"
    echo "[rollback] restored symlink: $TARGET -> $orig_link"
    echo "[rollback] content sha256=$(sha_of "$TARGET")"
  elif [ -f "$BACKUP_DIR/kernel-ranchu.pre-apply.gz" ] || [ -f "$BACKUP_DIR/kernel-ranchu.orig.gz" ]; then
    backup_file="$BACKUP_DIR/kernel-ranchu.pre-apply.gz"
    [ -f "$backup_file" ] || backup_file="$BACKUP_DIR/kernel-ranchu.orig.gz"
    tmp="$SYSDIR/.kernel-ranchu.rollback.$$"
    cp "$backup_file" "$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" "$TARGET"
    echo "[rollback] restored regular file from $backup_file"
    echo "[rollback] content sha256=$(sha_of "$TARGET")"
  else
    die "no rollback manifest/backup found in $BACKUP_DIR"
  fi
  echo "[rollback] done. Cold-restart the emulator for the original kernel to load."
  exit 0
fi

# --------------------------- common pre-checks ---------------------------
[ -f "$SRC" ] || die "patched kernel not found: $SRC"
[ -d "$SYSDIR" ] || die "sysdir_fixed not found: $SYSDIR"
[ -e "$TARGET" ] || [ -L "$TARGET" ] || die "target kernel-ranchu not found: $TARGET"

src_sha="$(sha_of "$SRC")"
if [ -n "$expected_sha" ] && [ "$src_sha" != "$expected_sha" ]; then
  die "source sha mismatch: $src_sha != expected $expected_sha ($SHA_FILE)"
fi
if ! gzip -t "$SRC" 2>/dev/null; then
  die "source is not a valid gzip file: $SRC"
fi

cur_sha="$(sha_of "$TARGET")"
if [ -L "$TARGET" ]; then
  cur_type="symlink -> $(readlink "$TARGET")"
  cur_real="$(resolve_target_file "$TARGET")"
  cur_real_sha="$(sha_of "$cur_real")"
else
  cur_type="regular file"
  cur_real="$TARGET"
  cur_real_sha="$cur_sha"
fi

# ------------------------------- dry-run ---------------------------------
if [ "$MODE" = "dry-run" ]; then
  cat <<EOF
[plan] source        : $SRC
[plan] source sha256 : $src_sha
[plan] target        : $TARGET
[plan] target type   : $cur_type
[plan] target sha256 : $cur_sha (content: $cur_real_sha)
[plan] backup dir    : $BACKUP_DIR
[plan] action        : backup original symlink/file metadata + content to backup dir,
                       copy $SRC to a temp file in $SYSDIR, verify sha256,
                       then atomically rename over $TARGET (symlink itself replaced;
                       SDK target $cur_real is NOT modified).
[plan] rollback      : $0 --rollback [--sysdir ...] [--backup-dir ...]
[plan] dry-run only, nothing written. Re-run with --apply to deploy.
EOF
  exit 0
fi

# --------------------------------- apply ---------------------------------
mkdir -p "$BACKUP_DIR"

# Idempotence: already applied with manifest present.
if [ "$cur_sha" = "$src_sha" ] && [ -f "$BACKUP_DIR/original_is_symlink" -o -f "$BACKUP_DIR/kernel-ranchu.pre-apply.gz" ]; then
  echo "[apply] target already has patched kernel sha256=$cur_sha; nothing to do."
  echo "[apply] rollback manifest is in $BACKUP_DIR"
  exit 0
fi

backup_content="$BACKUP_DIR/kernel-ranchu.pre-apply.gz"
cp "$cur_real" "$backup_content"
chmod 0644 "$backup_content"
sha_of "$cur_real" > "$BACKUP_DIR/original_sha256.txt"
sha_of "$backup_content" > "$BACKUP_DIR/backup_sha256.txt"
if [ -L "$TARGET" ]; then
  readlink "$TARGET" > "$BACKUP_DIR/original_symlink_target.txt"
  : > "$BACKUP_DIR/original_is_symlink"
else
  rm -f "$BACKUP_DIR/original_is_symlink" "$BACKUP_DIR/original_symlink_target.txt"
fi
echo "[apply] backed up original ($cur_type, sha256=$cur_sha) to $backup_content"

# Copy source into a sibling temp file, verify, then atomic rename over symlink.
tmp="$SYSDIR/.kernel-ranchu.new.$$"
trap 'rm -f "$tmp"' EXIT
cp "$SRC" "$tmp"
chmod 0644 "$tmp"
tmp_sha="$(sha_of "$tmp")"
[ "$tmp_sha" = "$src_sha" ] || die "temp copy sha mismatch: $tmp_sha != $src_sha"
gzip -t "$tmp" || die "temp copy gzip check failed"
mv -f "$tmp" "$TARGET"
trap - EXIT

new_sha="$(sha_of "$TARGET")"
[ "$new_sha" = "$src_sha" ] || die "post-apply sha mismatch: $new_sha != $src_sha"
if [ -L "$TARGET" ]; then
  die "target is still a symlink after replace!"
fi
# If original was a symlink, prove the SDK target content was not modified.
if [ -f "$BACKUP_DIR/original_is_symlink" ]; then
  sdk_after="$(sha_of "$cur_real")"
  [ "$sdk_after" = "$cur_real_sha" ] || die "SDK target changed unexpectedly: $cur_real"
  echo "[apply] shared SDK target untouched: $cur_real (sha256=$sdk_after)"
fi

sha_of "$TARGET" > "$BACKUP_DIR/applied_sha256.txt"
echo "[apply] OK: $TARGET is now a regular file, sha256=$new_sha"
echo "[apply] rollback: $0 --rollback --sysdir \"$SYSDIR\" --backup-dir \"$BACKUP_DIR\""
echo "[apply] NEXT: COLD-RESTART emulator (kill qemu process, then start AVD); adb reboot is NOT enough."
echo "[apply] Verify after boot: uname -a | grep 4.19.157-perf+ ; cat /proc/version ; getprop ro.kernel.version"
