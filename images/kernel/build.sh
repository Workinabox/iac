#!/usr/bin/env bash
# Build a pinned, Firecracker-compatible x86_64 `vmlinux` from kernel source.
#
# WHY a custom build (vs kernel/fetch.sh's prebuilt CI kernel): the WorkInABox run
# model needs a guest kernel that supports overlayfs (read-only base + per-instance
# overlay), virtio-vsock (agent <-> backend channel), and the options systemd needs as
# PID 1 (cgroups v2, etc.). The prebuilt Firecracker CI kernels do not guarantee all of
# these built-in, so we compile our own with the config fragment below.
#
# LINUX / CI ONLY. This compiles a Linux kernel and CANNOT run on macOS — it is meant to
# run in CI (Ubuntu) or on a Linux box with the kernel build toolchain installed. It only
# produces the artifact (out/vmlinux); it does not upload it.
#
# Usage:
#   ./build.sh                     # -> out/vmlinux
#   OUT_DIR=<dir> ./build.sh
#
# Requires (Ubuntu): build-essential bc bison flex libelf-dev libssl-dev cpio curl xz-utils.
set -euo pipefail

log() { echo "[wiab-kernel-build] $*"; }

# --- kernel version ---------------------------------------------------------
# Track the 6.1 LTS series (modern enough for cgroups v2 / systemd, still Firecracker-
# friendly). Resolve the CURRENT 6.1 point release from kernel.org at build time rather than
# hardcoding a number: kernel.org rolls the point release forward and removes the tarball for
# the previous one, so any hardcoded pin eventually 404s. releases.json is authoritative.
KERNEL_SERIES="6.1"
KERNEL_VERSION="$(curl -fsSL https://www.kernel.org/releases.json 2>/dev/null \
  | jq -r --arg s "${KERNEL_SERIES}." 'first(.releases[] | select(.version | startswith($s)) | .version)')"
if [ -z "${KERNEL_VERSION}" ] || [ "${KERNEL_VERSION}" = "null" ]; then
  log "FATAL: could not resolve current ${KERNEL_SERIES} release from kernel.org releases.json"
  exit 1
fi
KERNEL_MAJOR="${KERNEL_VERSION%%.*}"
KERNEL_TARBALL="linux-${KERNEL_VERSION}.tar.xz"
log "resolved current ${KERNEL_SERIES} LTS: ${KERNEL_VERSION}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/../out}"
DEST="$OUT_DIR/vmlinux"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 2)}"

if [ "$(uname -s)" != "Linux" ]; then
  log "FATAL: this builds a Linux kernel and only runs on Linux (CI). Host is $(uname -s)."
  exit 1
fi

# --- config fragment --------------------------------------------------------
# Merged on top of the kernel's own `make defconfig` baseline. Every option here is
# built-in (=y, not a module) so the guest boots from vmlinux + initramfs with no
# module loading. Grouped by why WorkInABox needs it.
FRAGMENT="$(mktemp)"
trap 'rm -f "$FRAGMENT"' EXIT
cat > "$FRAGMENT" <<'FRAG'
# --- overlayfs: read-only base image (lowerdir) + per-instance overlay (upper/work) ---
CONFIG_OVERLAY_FS=y

# --- virtio-vsock: in-guest agent <-> backend channel (guest side of vsock) ---
# The HOST side needs CONFIG_VHOST_VSOCK (the `vhost_vsock` module, loaded by
# scripts/provision.sh). This kernel is the GUEST, so it only needs the virtio driver.
CONFIG_VSOCKETS=y
CONFIG_VIRTIO_VSOCKETS=y

# --- virtio transport + block/net devices (Firecracker exposes virtio over MMIO) ---
CONFIG_VIRTIO=y
CONFIG_VIRTIO_MMIO=y
CONFIG_VIRTIO_PCI=y
CONFIG_VIRTIO_BLK=y
CONFIG_VIRTIO_NET=y

# --- filesystems: ext4 for /dev/vda (base) and /dev/vdb/vdc (overlay + agent drive) ---
CONFIG_EXT4_FS=y

# --- initramfs + early boot (assemble the overlay root, switch_root into systemd) ---
CONFIG_BLK_DEV_INITRD=y
CONFIG_DEVTMPFS=y
CONFIG_DEVTMPFS_MOUNT=y
CONFIG_TMPFS=y
CONFIG_TMPFS_POSIX_ACL=y
CONFIG_TMPFS_XATTR=y

# --- kernel IP autoconfiguration for the `ip=` boot arg (guest networking) ---
CONFIG_IP_PNP=y

# --- options systemd needs as PID 1 (cgroups v2 unified hierarchy + friends) ---
CONFIG_CGROUPS=y
CONFIG_CGROUP_SCHED=y
CONFIG_CGROUP_PIDS=y
CONFIG_MEMCG=y
CONFIG_CPUSETS=y
CONFIG_NAMESPACES=y
CONFIG_NET_NS=y
CONFIG_PID_NS=y
CONFIG_IPC_NS=y
CONFIG_UTS_NS=y
CONFIG_USER_NS=y
CONFIG_INOTIFY_USER=y
CONFIG_SIGNALFD=y
CONFIG_TIMERFD=y
CONFIG_EPOLL=y
CONFIG_FHANDLE=y
CONFIG_SECCOMP=y
CONFIG_SECCOMP_FILTER=y
CONFIG_FANOTIFY=y
CONFIG_CRYPTO_USER_API_HASH=y
CONFIG_PROC_FS=y
CONFIG_SYSFS=y
CONFIG_AUTOFS_FS=y

# --- keep the console usable for boot logs / debugging ---
CONFIG_SERIAL_8250=y
CONFIG_SERIAL_8250_CONSOLE=y
FRAG

# --- fetch source -----------------------------------------------------------
WORKDIR="$(mktemp -d)"
trap 'rm -f "$FRAGMENT"; rm -rf "$WORKDIR"' EXIT
log "fetching linux ${KERNEL_VERSION}"
# Try the CDN, its edge mirror, then the www redirect. Print each mirror's HTTP status on
# failure so a stubborn fetch is diagnosable from the CI log.
fetched=0
for host in cdn.kernel.org mirrors.edge.kernel.org www.kernel.org; do
  url="https://${host}/pub/linux/kernel/v${KERNEL_MAJOR}.x/${KERNEL_TARBALL}"
  log "trying ${url}"
  if curl -fSL --retry 3 --retry-delay 2 -o "$WORKDIR/$KERNEL_TARBALL" "$url"; then
    log "downloaded from ${host}"; fetched=1; break
  fi
  log "  ${host} -> HTTP $(curl -s -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || echo error)"
done
[ "$fetched" = 1 ] || { log "FATAL: could not download ${KERNEL_TARBALL} from any mirror"; exit 1; }
log "extracting"
tar -xf "$WORKDIR/$KERNEL_TARBALL" -C "$WORKDIR"
SRC="$WORKDIR/linux-${KERNEL_VERSION}"

# --- configure --------------------------------------------------------------
log "make defconfig + merging WorkInABox fragment"
make -C "$SRC" defconfig
# merge_config.sh applies our fragment on top of .config and re-runs olddefconfig so
# any option our fragment implies is resolved.
"$SRC/scripts/kconfig/merge_config.sh" -m -O "$SRC" "$SRC/.config" "$FRAGMENT"
make -C "$SRC" olddefconfig

# --- build ------------------------------------------------------------------
log "building vmlinux (-j${JOBS})"
make -C "$SRC" -j"${JOBS}" vmlinux

mkdir -p "$OUT_DIR"
install -m 0644 "$SRC/vmlinux" "$DEST"
log "done: $DEST ($(du -h "$DEST" | cut -f1))"
log "kernel ${KERNEL_VERSION} with overlayfs + virtio-vsock + virtio-blk/net + ext4 + cgroups v2"
