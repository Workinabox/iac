#!/usr/bin/env bash
# Entrypoint for the agent-team container.
#
# How a run's payload reaches this container is the one piece of the design that is not
# settled yet — the backend currently launches the sandbox but does not hand it a task.
# Until that protocol lands, this reads a payload file from WIAB_TEAM_PAYLOAD (default
# /workspace/payload.json), so the image is ready the moment the backend can write one.
#
# Failing loudly with an explanation beats a container that exits 0 having done nothing.
set -euo pipefail

PAYLOAD="${WIAB_TEAM_PAYLOAD:-/workspace/payload.json}"

if [ "$#" -gt 0 ]; then
  # Explicit arguments win, so the image stays usable for debugging:
  #   docker run ... wiab-team-developer validate-config
  exec wiab-team "$@"
fi

if [ ! -f "$PAYLOAD" ]; then
  echo "[wiab-team] no payload at $PAYLOAD" >&2
  echo "[wiab-team] set WIAB_TEAM_PAYLOAD, or pass arguments to run wiab-team directly" >&2
  exit 2
fi

exec wiab-team run --input-file "$PAYLOAD"
