#!/usr/bin/env bash
# Entrypoint for the agent-team container.
#
# A team is a long-lived worker: it pulls issues from its board one at a time and keeps
# running between them. So the default mode is `wiab-team work`, which polls until the
# container is stopped.
#
# The one-shot path is still here for a single issue handed over as a file (debugging, or
# a run driven by hand): set WIAB_TEAM_PAYLOAD and that file is run instead.
#
# Failing loudly with an explanation beats a container that exits 0 having done nothing.
set -euo pipefail

if [ "$#" -gt 0 ]; then
  # Explicit arguments win, so the image stays usable for debugging:
  #   docker run ... wiab-team-developer validate-config
  exec wiab-team "$@"
fi

PAYLOAD="${WIAB_TEAM_PAYLOAD:-}"
if [ -n "$PAYLOAD" ]; then
  if [ ! -f "$PAYLOAD" ]; then
    echo "[wiab-team] WIAB_TEAM_PAYLOAD is set to $PAYLOAD, but there is no file there" >&2
    exit 2
  fi
  exec wiab-team run --input-file "$PAYLOAD"
fi

# `work` validates its own configuration and names whichever variable is missing, so
# there is nothing to check here beyond pointing at the failure when it happens.
exec wiab-team work
