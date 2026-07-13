# WorkInABox agent-native container image — base role.
#
# Unlike the Firecracker rootfs images (../../base — systemd PID 1, packed into an ext4), this
# image runs the wiab-agent binary DIRECTLY as the container ENTRYPOINT — no systemd, no init.
# It is what the Docker VmRuntime launches: one container per agent, configured entirely via env
# (WIAB_AGENT_ID, WIAB_MODEL_ENDPOINT). Built by ../build.sh, which stages the wiab-agent binary
# into this build context.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

# Common CLI tooling shared by every role (mirrors the Firecracker base image), plus the CA
# certs the agent needs to reach a model endpoint over TLS.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates git curl python3 \
 && update-ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# Non-root user the container runs as. The Docker runtime additionally drops all capabilities,
# sets no-new-privileges, and makes the rootfs read-only (with a /tmp tmpfs).
RUN useradd --create-home --shell /bin/bash wiab

# The agent binary, staged into the build context by ../build.sh.
COPY wiab-agent /usr/local/bin/wiab-agent
RUN chmod 0755 /usr/local/bin/wiab-agent

USER wiab
WORKDIR /home/wiab
ENTRYPOINT ["/usr/local/bin/wiab-agent"]
