# WorkInABox Firecracker "developer" role rootfs.
#
# Thin child layer over the headless base: adds the Rust toolchain + a C build
# environment so developer agents can compile. This is the "base extended per role"
# mechanism — a role is just a child image on wiab-vm-base.
#
# Built by ../build.sh AFTER base (which tags wiab-vm-base:latest). Packed into
# developer.ext4; read-only at runtime with a per-instance overlay.
FROM wiab-vm-base:latest

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential pkg-config \
 && rm -rf /var/lib/apt/lists/*

# Rust via rustup, installed system-wide so any guest user gets cargo/rustc on PATH.
ENV RUSTUP_HOME=/opt/rust \
    CARGO_HOME=/opt/rust \
    PATH=/opt/rust/bin:$PATH
RUN curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs \
      | sh -s -- -y --no-modify-path --profile minimal --default-toolchain stable \
 && chmod -R a+rX /opt/rust \
 && /opt/rust/bin/rustc --version \
 && /opt/rust/bin/cargo --version

# Make cargo/rustc visible on login shells inside the guest.
RUN printf 'export RUSTUP_HOME=/opt/rust\nexport CARGO_HOME=/opt/rust\nexport PATH=/opt/rust/bin:$PATH\n' \
      > /etc/profile.d/rust.sh

CMD ["/sbin/init"]
