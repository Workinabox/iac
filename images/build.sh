#!/usr/bin/env bash
# Build a WorkInABox Firecracker rootfs image for one template.
#
# For a template (base|developer): docker build the image, docker export its
# filesystem, and pack that into a fixed-size raw ext4 file (<template>.ext4) in
# the output dir. `developer` extends `base`, so `base` is always built first.
#
# Usage:
#   ./build.sh <template>          # template = base | developer
#   ./build.sh base
#   ./build.sh developer
#
# Env / options:
#   OUT_DIR   output directory for the .ext4 (default: ./out)
#   SIZE_MB   ext4 image size in MiB (default per template; see below)
#
# The .ext4 is read-only at runtime; per-instance writes go to an overlay
# (see guest/README.md). Intended to run in CI and upload to Azure blob — this
# script only builds the artifacts, it does not upload them.
set -euo pipefail

log() { echo "[wiab-image-build] $*"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/out}"

# Per-template defaults (MiB). developer carries the Rust toolchain (~1-2 GB).
default_size() {
  case "$1" in
    base)      echo 2048 ;;
    developer) echo 6144 ;;
    *)         echo 2048 ;;
  esac
}

usage() {
  echo "usage: $0 <base|developer>" >&2
  echo "  OUT_DIR=<dir> SIZE_MB=<mib> MKE2FS=<path> $0 <template>" >&2
  exit 2
}

# Resolve a real e2fsprogs mke2fs that supports `-d` (populate an ext4 straight from a
# directory — no loop mount, no root). Prefer standard system / Homebrew keg locations over a
# bare PATH lookup so we don't silently pick up an unrelated mke2fs (e.g. the one bundled with
# the Android SDK). Override with MKE2FS=/path/to/mke2fs. Sets MKE2FS_BIN; returns non-zero if
# nothing suitable is found.
MKE2FS_BIN=""
resolve_mke2fs() {
  local c resolved help
  local candidates=("${MKE2FS:-}" /sbin/mke2fs /usr/sbin/mke2fs /usr/local/sbin/mke2fs \
    /opt/homebrew/opt/e2fsprogs/sbin/mke2fs /usr/local/opt/e2fsprogs/sbin/mke2fs mke2fs)
  for c in "${candidates[@]}"; do
    [ -n "$c" ] || continue
    resolved="$(command -v "$c" 2>/dev/null || true)"
    [ -n "$resolved" ] || continue
    # Capability gate: usage text must advertise `-d root-directory` (the populate-from-dir
    # flag we rely on). Capture first, then grep, so pipefail doesn't mask a match.
    help="$("$resolved" 2>&1 || true)"
    if printf '%s\n' "$help" | grep -q -- '-d root-directory'; then
      MKE2FS_BIN="$resolved"
      return 0
    fi
  done
  return 1
}

# Build one template's docker image and pack its exported fs into an ext4 file.
build_template() {
  local template="$1" dockerfile image tag container tarball ext4 size_mb rootfs_dir

  dockerfile="$SCRIPT_DIR/$template/Dockerfile"
  [ -f "$dockerfile" ] || { log "FATAL: no Dockerfile for template '$template' at $dockerfile"; exit 1; }

  # base is tagged wiab-vm-base:latest so developer's FROM can find it.
  if [ "$template" = "base" ]; then
    tag="wiab-vm-base:latest"
  else
    tag="wiab-vm-$template:latest"
  fi
  image="$tag"

  size_mb="${SIZE_MB:-$(default_size "$template")}"
  ext4="$OUT_DIR/$template.ext4"

  # Build context is images/ so the Dockerfiles can COPY guest/*. SSH_PUBKEY (the demo login
  # key baked into base/Dockerfile's wiab user) is passed through as a build-arg; empty is fine
  # (the account is created with no authorized_keys, so no key is ever hardcoded).
  log "building docker image $image (context $SCRIPT_DIR, dockerfile $dockerfile)"
  docker build --build-arg SSH_PUBKEY="${SSH_PUBKEY:-}" -t "$image" -f "$dockerfile" "$SCRIPT_DIR"

  mkdir -p "$OUT_DIR"
  local workdir
  workdir="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$workdir'" RETURN

  tarball="$workdir/$template.tar"
  container="$(docker create "$image")"
  log "exporting container filesystem"
  docker export "$container" -o "$tarball"
  docker rm "$container" >/dev/null

  log "creating ${size_mb}MiB ext4 image at $ext4"
  rm -f "$ext4"
  # Allocate the fixed-size raw file.
  truncate -s "${size_mb}M" "$ext4"

  # Preferred path: mke2fs -d populates the fs directly from a directory, no root,
  # no loop mount. We first unpack the export tarball into a staging dir.
  rootfs_dir="$workdir/rootfs"
  mkdir -p "$rootfs_dir"
  log "unpacking export tarball"
  tar -xf "$tarball" -C "$rootfs_dir"

  log "packing ext4 with $MKE2FS_BIN -d (no mount required)"
  "$MKE2FS_BIN" -F -t ext4 -d "$rootfs_dir" "$ext4" >/dev/null

  log "done: $ext4 ($(du -h "$ext4" | cut -f1))"
}

[ $# -eq 1 ] || usage
TEMPLATE="$1"

# Fail fast (before the long docker build) if we can't pack an ext4.
if ! resolve_mke2fs; then
  log "FATAL: no e2fsprogs 'mke2fs' supporting -d (populate from a directory) was found."
  log "  Install e2fsprogs (Linux: apt-get install e2fsprogs; macOS: brew install e2fsprogs),"
  log "  or point MKE2FS at one: MKE2FS=/path/to/mke2fs $0 $TEMPLATE"
  exit 1
fi
log "using mke2fs: $MKE2FS_BIN"

case "$TEMPLATE" in
  base)
    build_template base
    ;;
  developer)
    # developer FROM wiab-vm-base:latest — build base first so the layer exists.
    log "developer extends base — building base first"
    build_template base
    build_template developer
    ;;
  *)
    log "FATAL: unknown template '$TEMPLATE'"
    usage
    ;;
esac

log "build complete"
