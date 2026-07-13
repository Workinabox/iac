#!/usr/bin/env bash
# Build the WorkInABox agent-native container images (base + developer).
#
# These are what the Docker VmRuntime launches: the wiab-agent binary as the container
# ENTRYPOINT (no systemd), one container per agent. `developer` extends `base`, so base is
# always built first. The wiab-agent binary is staged into the base build context.
#
# Usage:
#   ./build.sh [base|developer|all]     # default: all
#
# Env:
#   AGENT_BIN  path to a LINUX wiab-agent binary (default: cargo build -p wiab-agent --release)
#   TAG        image tag (default: latest) -> wiab-agent-base:<TAG>, wiab-agent-developer:<TAG>
#
# The tag pair matches the Docker runtime's defaults (WIAB_DOCKER_IMAGE_PREFIX=wiab-agent-,
# WIAB_DOCKER_IMAGE_TAG=latest), so template "base"/"developer" resolve to these images.
set -euo pipefail

log() { echo "[wiab-agent-image] $*"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_DIR="$(cd "$SCRIPT_DIR/../../../backend" && pwd)"
TAG="${TAG:-latest}"

# Resolve a linux wiab-agent binary into $AGENT_BIN, building it if not supplied.
resolve_agent_bin() {
  if [ -n "${AGENT_BIN:-}" ]; then
    [ -f "$AGENT_BIN" ] || { log "FATAL: AGENT_BIN=$AGENT_BIN not found"; exit 1; }
    return
  fi
  log "AGENT_BIN not set — building wiab-agent (release) from $BACKEND_DIR"
  ( cd "$BACKEND_DIR" && cargo build --release -p wiab-agent )
  AGENT_BIN="$BACKEND_DIR/target/release/wiab-agent"
  [ -f "$AGENT_BIN" ] || { log "FATAL: build did not produce $AGENT_BIN"; exit 1; }
}

build_base() {
  resolve_agent_bin
  local ctx
  ctx="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$ctx'" RETURN
  cp "$AGENT_BIN" "$ctx/wiab-agent"
  cp "$SCRIPT_DIR/agent-base/Dockerfile" "$ctx/Dockerfile"
  log "building wiab-agent-base:$TAG (agent binary: $AGENT_BIN)"
  docker build -t "wiab-agent-base:$TAG" "$ctx"
}

build_developer() {
  log "building wiab-agent-developer:$TAG (FROM wiab-agent-base:$TAG)"
  docker build --build-arg BASE_TAG="$TAG" -t "wiab-agent-developer:$TAG" \
    -f "$SCRIPT_DIR/agent-developer/Dockerfile" "$SCRIPT_DIR/agent-developer"
}

case "${1:-all}" in
  base)      build_base ;;
  developer) log "developer extends base — building base first"; build_base; build_developer ;;
  all)       build_base; build_developer ;;
  *)         log "usage: $0 [base|developer|all]"; exit 2 ;;
esac

log "build complete"
