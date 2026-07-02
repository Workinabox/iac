#!/usr/bin/env bash
# Fetch/pin a known-good Firecracker-compatible x86_64 vmlinux.
#
# Reuses the Firecracker CI S3 kernel URL style already referenced by
# scripts/provision.sh (fc_test_kernel_url). Pin the version here so image builds
# and host provisioning agree on one kernel.
#
# Usage:
#   ./fetch.sh              # download into ./out/vmlinux (or $OUT_DIR)
#   OUT_DIR=<dir> ./fetch.sh
#
# The guest run model (read-only role image + per-instance overlay) needs the
# kernel to have overlayfs; virtio-net + virtio-blk + ext4 are also required.
# This script only downloads a prebuilt kernel and prints a verification reminder;
# it does NOT build a kernel. If overlayfs is missing, a custom kernel build with
# an appropriate config fragment is needed (documented in guest/README.md and the
# plan — not implemented here).
set -euo pipefail

log() { echo "[wiab-kernel-fetch] $*"; }

# --- pinned kernel ----------------------------------------------------------
# Firecracker CI kernels, same S3 bucket/style as provision.sh's smoke test.
KERNEL_VERSION="5.10.223"
KERNEL_URL="https://s3.amazonaws.com/spec.ccfc.min/firecracker-ci/v1.10/x86_64/vmlinux-${KERNEL_VERSION}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/out}"
DEST="$OUT_DIR/vmlinux"

mkdir -p "$OUT_DIR"
log "fetching vmlinux ${KERNEL_VERSION}"
log "  from $KERNEL_URL"
curl -fsSL -o "$DEST" "$KERNEL_URL"
log "saved to $DEST ($(du -h "$DEST" | cut -f1))"

# --- verification reminder --------------------------------------------------
# We can't easily introspect a bzImage/ELF vmlinux config here; remind the human
# to confirm the required features before relying on this kernel.
cat <<'NOTE'

[wiab-kernel-fetch] REMINDER — verify this kernel supports:
[wiab-kernel-fetch]   overlayfs   (CONFIG_OVERLAY_FS)  — REQUIRED for the per-instance overlay
[wiab-kernel-fetch]   virtio-net  (CONFIG_VIRTIO_NET)  — guest networking
[wiab-kernel-fetch]   virtio-blk  (CONFIG_VIRTIO_BLK)  — /dev/vda, /dev/vdb
[wiab-kernel-fetch]   ext4        (CONFIG_EXT4_FS)     — rootfs + overlay filesystem
[wiab-kernel-fetch]
[wiab-kernel-fetch] Quick check: boot a throwaway Firecracker VM with base.ext4 and, in the
[wiab-kernel-fetch] guest, run `cat /proc/filesystems | grep overlay` and `ls /sys/module/virtio_net`.
[wiab-kernel-fetch] If overlayfs is MISSING, a custom kernel build is required (config fragment
[wiab-kernel-fetch] with the four options above =y). This script does NOT build a kernel.
NOTE
