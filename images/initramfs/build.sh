#!/usr/bin/env bash
# Build the WorkInABox microVM initramfs (a busybox-based cpio.gz).
#
# The initramfs holds a static busybox + the `init` script in this directory. At boot the
# kernel unpacks it, runs /init (PID 1), which mounts the read-only base image (/dev/vda) as
# an overlayfs lowerdir, the per-instance overlay (/dev/vdb) as upper+work, assembles the
# overlay root, and switch_root's into systemd. See `init` for the full drive contract.
#
# LINUX / CI ONLY (cpio + a static busybox). Produces out/initramfs; does not upload it.
#
# Usage:
#   ./build.sh                      # -> out/initramfs
#   OUT_DIR=<dir> BUSYBOX=<path> ./build.sh
#
# busybox: taken from $BUSYBOX, else a `busybox` on PATH (Ubuntu: apt-get install busybox-static,
# which installs /bin/busybox as a static binary). A static busybox is required so it runs with
# no shared libraries inside the initramfs.
set -euo pipefail

log() { echo "[wiab-initramfs] $*"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/../out}"
DEST="$OUT_DIR/initramfs"

# --- locate a static busybox ------------------------------------------------
BUSYBOX_BIN="${BUSYBOX:-$(command -v busybox || true)}"
[ -n "$BUSYBOX_BIN" ] || {
  log "FATAL: no busybox found. Install it (Ubuntu: apt-get install -y busybox-static) or set BUSYBOX=/path/to/busybox."
  exit 1
}
log "using busybox: $BUSYBOX_BIN"

# --- assemble the initramfs tree --------------------------------------------
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT"/bin "$ROOT"/proc "$ROOT"/sys "$ROOT"/dev "$ROOT"/mnt

install -m 0755 "$BUSYBOX_BIN" "$ROOT/bin/busybox"

# Applet symlinks needed by init (sh + the mount/switch_root/mkdir/echo/cat toolchain).
# Prefer busybox's own applet list; fall back to an explicit set if that fails.
if ! (cd "$ROOT/bin" && "./busybox" --list >/dev/null 2>&1 \
      && for a in $("./busybox" --list); do ln -sf busybox "$a"; done); then
  for a in sh mount umount mkdir switch_root echo cat ln ls; do
    ln -sf busybox "$ROOT/bin/$a"
  done
fi

install -m 0755 "$SCRIPT_DIR/init" "$ROOT/init"

# --- pack cpio.gz -----------------------------------------------------------
mkdir -p "$OUT_DIR"
log "packing initramfs (newc cpio + gzip)"
( cd "$ROOT" && find . -print0 | cpio --null -o -H newc 2>/dev/null | gzip -9 ) > "$DEST"
log "done: $DEST ($(du -h "$DEST" | cut -f1))"
