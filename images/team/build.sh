#!/usr/bin/env bash
# Build the WorkInABox agent-team container images (base + developer).
#
# The counterpart to ../agent/build.sh. These are what the Docker VmRuntime launches when
# WIAB_AGENT_RUNTIME=langgraph: the Python/LangGraph team from the sw-dev-team repo, one
# container per run. `developer` extends `base`, so base is always built first. The
# sw-dev-team source is staged into the base build context.
#
# Usage:
#   ./build.sh [base|developer|all]     # default: all
#
# Env:
#   TEAM_SRC  path to the sw-dev-team checkout (default: the sibling repo in this workspace)
#   TAG       image tag (default: latest) -> wiab-team-base:<TAG>, wiab-team-developer:<TAG>
#
# The tag pair matches the Docker runtime's defaults for this runtime
# (WIAB_DOCKER_IMAGE_PREFIX=wiab-team-, WIAB_DOCKER_IMAGE_TAG=latest), so template
# "base"/"developer" resolve to these images.
set -euo pipefail

log() { echo "[wiab-team-image] $*"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEAM_SRC="${TEAM_SRC:-$(cd "$SCRIPT_DIR/../../../sw-dev-team" 2>/dev/null && pwd || true)}"
TAG="${TAG:-latest}"

build_base() {
  [ -n "$TEAM_SRC" ] && [ -f "$TEAM_SRC/pyproject.toml" ] \
    || { log "FATAL: TEAM_SRC=${TEAM_SRC:-unset} is not a sw-dev-team checkout"; exit 1; }

  local ctx
  ctx="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$ctx'" RETURN

  # Stage only what the package needs to build — no .git, no .venv, no caches.
  mkdir -p "$ctx/sw-dev-team"
  ( cd "$TEAM_SRC" && tar --exclude=.git --exclude=.venv --exclude='__pycache__' \
      --exclude='.pytest_cache' --exclude='.mypy_cache' --exclude=target \
      -cf - pyproject.toml README.md LICENSE src ) | tar -xf - -C "$ctx/sw-dev-team"

  cp "$SCRIPT_DIR/team-base/Dockerfile" "$ctx/Dockerfile"
  cp "$SCRIPT_DIR/entrypoint.sh" "$ctx/entrypoint.sh"

  log "building wiab-team-base:$TAG (source: $TEAM_SRC)"
  docker build -t "wiab-team-base:$TAG" "$ctx"
}

build_developer() {
  log "building wiab-team-developer:$TAG (FROM wiab-team-base:$TAG)"
  docker build --build-arg BASE_TAG="$TAG" -t "wiab-team-developer:$TAG" \
    -f "$SCRIPT_DIR/team-developer/Dockerfile" "$SCRIPT_DIR/team-developer"
}

case "${1:-all}" in
  base)      build_base ;;
  developer) log "developer extends base — building base first"; build_base; build_developer ;;
  all)       build_base; build_developer ;;
  *)         log "usage: $0 [base|developer|all]"; exit 2 ;;
esac

log "build complete"
