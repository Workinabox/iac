# WorkInABox agent-team container image — base role.
#
# The counterpart to ../../agent/agent-base: same shape (no systemd, one container per run,
# configured entirely via env), but the agent is the Python/LangGraph team from the
# sw-dev-team repo rather than the wiab-agent binary. The Docker VmRuntime launches this
# family when WIAB_AGENT_RUNTIME=langgraph, resolving template "base"/"developer" to
# wiab-team-base / wiab-team-developer.
#
# Two things this image needs that agent-base does not:
#   - Node, because the Claude Agent SDK drives the `claude` CLI as a subprocess.
#   - A writable /workspace, because the team clones a repo and adds a git worktree per
#     developer. The runtime mounts that as a tmpfs; the rootfs stays read-only.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

# Common CLI tooling (mirrors agent-base) plus the CA certs needed to reach the API.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates git curl python3 python3-venv \
 && update-ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# Node + the Claude Code CLI. The Python SDK shells out to it; without it every agent turn
# fails with CLINotFoundError.
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
 && apt-get install -y --no-install-recommends nodejs \
 && npm install -g @anthropic-ai/claude-code \
 && npm cache clean --force \
 && rm -rf /var/lib/apt/lists/* \
 && claude --version

# uv, then the team package into a system-wide venv so the wiab-team entrypoint is on PATH
# for the unprivileged user.
#
# A pre-built wheel, staged into this context by ../build.sh — either downloaded from a
# release or built from a local checkout. Installing a wheel rather than a source tree keeps
# the two paths identical, and is required in any case: the package derives its version from
# the git tag, which a source copy without .git cannot supply.
# uv via its official installer rather than COPY --from=ghcr.io/astral-sh/uv, so the build
# needs no container-registry access — a stale ghcr credential on the builder otherwise makes
# the pull fail as denied instead of falling back to anonymous. The sibling agent image
# installs rustup the same way.
RUN curl --proto '=https' --tlsv1.2 -fsSL https://astral.sh/uv/install.sh \
      | env UV_INSTALL_DIR=/usr/local/bin sh \
 && uv --version
ENV VIRTUAL_ENV=/opt/wiab-team \
    PATH=/opt/wiab-team/bin:$PATH
ARG TEAM_WHEEL
COPY ${TEAM_WHEEL} /tmp/${TEAM_WHEEL}
RUN test -n "$TEAM_WHEEL" || { echo "TEAM_WHEEL build-arg is required; use ../build.sh" >&2; exit 1; } \
 && uv venv "$VIRTUAL_ENV" \
 && uv pip install --python "$VIRTUAL_ENV/bin/python" "/tmp/${TEAM_WHEEL}[claude,postgres,forge]" \
 && rm -rf "/tmp/${TEAM_WHEEL}" /root/.cache \
 && chmod -R a+rX "$VIRTUAL_ENV" \
 && wiab-team --help > /dev/null

# Records exactly which build went in, so a running container can be traced back to a
# release (or identified as a local dev build by its version suffix).
LABEL org.opencontainers.image.source="https://github.com/Workinabox/sw-dev-team"
LABEL com.workinabox.team-wheel="${TEAM_WHEEL}"

# Non-root user the container runs as. The Docker runtime additionally drops all capabilities,
# sets no-new-privileges, and makes the rootfs read-only (with /tmp and /workspace tmpfs).
#
# /opt/wiab-team-prompts is where an operator mounts tuned prompts. The packaged
# defaults are used for anything not overridden, so an empty mount is harmless and
# no rebuild is needed to change a prompt.
ENV WIAB_TEAM_PROMPTS_DIR=/opt/wiab-team-prompts
RUN useradd --create-home --shell /bin/bash wiab \
 && mkdir -p /workspace /opt/wiab-team-prompts \
 && chown wiab:wiab /workspace

COPY entrypoint.sh /usr/local/bin/wiab-team-entrypoint
RUN chmod 0755 /usr/local/bin/wiab-team-entrypoint

USER wiab
WORKDIR /workspace
ENTRYPOINT ["/usr/local/bin/wiab-team-entrypoint"]
