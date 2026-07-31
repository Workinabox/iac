#!/usr/bin/env bash
# Build the WorkInABox agent-team container images (base + developer).
#
# The counterpart to ../agent/build.sh. These are what the Docker VmRuntime launches when
# WIAB_AGENT_RUNTIME=langgraph: the Python/LangGraph team from the sw-dev-team repo, one
# container per run. `developer` extends `base`, so base is always built first.
#
# Both modes install a **wheel**, so a locally built image and a released one are produced
# the same way. That also pins what went in: the image is labelled with the version, and a
# released build is reproducible from the tag rather than from whatever happens to be
# checked out.
#
# Usage:
#   ./build.sh [base|developer|all]     # default: all
#
# Env:
#   TEAM_SRC      path to a sw-dev-team checkout — builds the wheel from it (local dev).
#                 Takes precedence over TEAM_VERSION.
#   TEAM_VERSION  release to install, e.g. 0.2.0 (default: the latest release).
#   TAG           image tag (default: latest) -> wiab-team-base:<TAG>, wiab-team-developer:<TAG>
#   TEAM_REPO     GitHub repo to fetch releases from (default: Workinabox/sw-dev-team)
#
# The tag pair matches the Docker runtime's defaults for this runtime
# (WIAB_DOCKER_IMAGE_PREFIX=wiab-team-, WIAB_DOCKER_IMAGE_TAG=latest), so template
# "base"/"developer" resolve to these images.
set -euo pipefail

log() { echo "[wiab-team-image] $*"; }
die() { log "FATAL: $*"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAG="${TAG:-latest}"
TEAM_REPO="${TEAM_REPO:-Workinabox/sw-dev-team}"

# Build the wheel from a local checkout. Used for local development, where the point is to
# test uncommitted work — so no clean-worktree guard here; the version carries a dev suffix
# and the image label records exactly what went in.
wheel_from_source() {
  local src="$1" dest="$2"
  [ -f "$src/pyproject.toml" ] || die "TEAM_SRC=$src is not a sw-dev-team checkout"
  command -v uv >/dev/null || die "uv is required to build from source (see https://docs.astral.sh/uv/)"

  log "building a wheel from $src" >&2
  rm -rf "$src/dist"
  ( cd "$src" && uv build --wheel ) >&2

  local wheel
  wheel="$(ls "$src"/dist/*.whl 2>/dev/null | head -1)"
  [ -n "$wheel" ] || die "uv build produced no wheel"
  cp "$wheel" "$dest/"
  basename "$wheel"
}

# Download a released wheel and verify it against the published checksum.
wheel_from_release() {
  local dest="$1" version="${TEAM_VERSION:-}" spec
  command -v gh >/dev/null || die "gh is required to download a release (or set TEAM_SRC)"

  if [ -n "$version" ]; then
    spec="v${version#v}"
  else
    spec="$(gh release view --repo "$TEAM_REPO" --json tagName -q .tagName)" \
      || die "no release found in $TEAM_REPO (tag one, or set TEAM_SRC to build locally)"
    log "no TEAM_VERSION set; using the latest release $spec" >&2
  fi

  log "downloading the wheel for $spec from $TEAM_REPO" >&2
  gh release download "$spec" --repo "$TEAM_REPO" --dir "$dest" \
    --pattern '*.whl' --pattern '*.whl.sha256' \
    || die "could not download release assets for $spec"

  local wheel
  wheel="$(ls "$dest"/*.whl 2>/dev/null | head -1)"
  [ -n "$wheel" ] || die "release $spec has no wheel asset"

  # The checksum is published alongside; a silently truncated download would
  # otherwise surface as a confusing pip error inside the build.
  ( cd "$dest" && sha256sum -c "$(basename "$wheel").sha256" ) >&2 \
    || die "checksum mismatch for $(basename "$wheel")"

  rm -f "$dest"/*.sha256
  basename "$wheel"
}

build_base() {
  local ctx wheel
  ctx="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$ctx'" RETURN

  if [ -n "${TEAM_SRC:-}" ]; then
    wheel="$(wheel_from_source "$TEAM_SRC" "$ctx")"
  else
    wheel="$(wheel_from_release "$ctx")"
  fi

  cp "$SCRIPT_DIR/team-base/Dockerfile" "$ctx/Dockerfile"
  cp "$SCRIPT_DIR/entrypoint.sh" "$ctx/entrypoint.sh"

  log "building wiab-team-base:$TAG ($wheel)"
  docker build --build-arg "TEAM_WHEEL=$wheel" -t "wiab-team-base:$TAG" "$ctx"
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
