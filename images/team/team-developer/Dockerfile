# WorkInABox agent-team "developer" role — thin child over team-base.
#
# Adds the Rust toolchain + a C build environment so the team can build and test the
# backend's own repos, mirroring ../../agent/agent-developer. Built by ../build.sh AFTER
# team-base. The ENTRYPOINT is inherited from the base.
ARG BASE_TAG=latest
FROM wiab-team-base:${BASE_TAG}

USER root
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential pkg-config \
 && rm -rf /var/lib/apt/lists/*

# Rust via rustup, installed system-wide so the team user gets cargo/rustc on PATH.
ENV RUSTUP_HOME=/opt/rust \
    CARGO_HOME=/opt/rust \
    PATH=/opt/rust/bin:$PATH
RUN curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs \
      | sh -s -- -y --no-modify-path --profile minimal --default-toolchain stable \
 && chmod -R a+rX /opt/rust \
 && /opt/rust/bin/rustc --version \
 && /opt/rust/bin/cargo --version

# Make cargo/rustc visible on login shells inside the container.
RUN printf 'export RUSTUP_HOME=/opt/rust\nexport CARGO_HOME=/opt/rust\nexport PATH=/opt/rust/bin:$PATH\n' \
      > /etc/profile.d/rust.sh

USER wiab
WORKDIR /workspace
