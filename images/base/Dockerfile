# WorkInABox Firecracker base rootfs — headless Ubuntu 24.04.
#
# systemd is PID 1 (Firecracker boots init=/sbin/init); openssh-server makes the
# guest reachable over virtio-net; the rest is the common CLI tooling shared by
# every role image. NO desktop/X/VNC packages — this is headless by design.
#
# The image filesystem is exported and packed into base.ext4 by ../build.sh; it is
# mounted READ-ONLY at runtime with a per-instance overlay (see ../guest/README.md).
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      systemd systemd-sysv \
      openssh-server openssh-client \
      iproute2 sudo \
      git curl ca-certificates python3 \
 && update-ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# --- login user -------------------------------------------------------------
# A passwordless-sudo login user reachable over ssh with the demo's key. The key is passed
# at build time as SSH_PUBKEY (by images.yml, from a repo secret) — NEVER hardcode a key.
# If SSH_PUBKEY is empty the account still exists but has no authorized_keys (no ssh login).
ARG SSH_PUBKEY=""
RUN useradd --create-home --shell /bin/bash wiab \
 && usermod -aG sudo wiab \
 && printf 'wiab ALL=(ALL) NOPASSWD:ALL\n' > /etc/sudoers.d/wiab \
 && chmod 0440 /etc/sudoers.d/wiab \
 && install -d -m 0700 -o wiab -g wiab /home/wiab/.ssh \
 && if [ -n "$SSH_PUBKEY" ]; then \
        printf '%s\n' "$SSH_PUBKEY" > /home/wiab/.ssh/authorized_keys; \
        chmod 0600 /home/wiab/.ssh/authorized_keys; \
        chown wiab:wiab /home/wiab/.ssh/authorized_keys; \
    fi

# --- guest boot units -------------------------------------------------------
# Network bring-up script + unit (configures the NIC from the kernel cmdline ip=).
COPY guest/wiab-guest-net.sh /usr/local/sbin/wiab-guest-net.sh
COPY guest/wiab-guest-net.service /etc/systemd/system/wiab-guest-net.service
RUN chmod 0755 /usr/local/sbin/wiab-guest-net.sh

# In-guest agent: mounts the /dev/vdc agent drive (ro) and execs /opt/agent/wiab-agent,
# ordered after the network unit. The binary + config come from the drive (built by the
# backend runtime at launch); the unit fails gracefully if the drive/binary is absent.
COPY guest/wiab-agent.service /etc/systemd/system/wiab-agent.service

# sshd needs its runtime dir; enable it plus our net + agent units for boot.
RUN mkdir -p /run/sshd \
 && systemctl enable ssh \
 && systemctl enable wiab-guest-net.service \
 && systemctl enable wiab-agent.service

# Firecracker has no real-time clock backend some services expect; keep the boot
# lean and predictable for a headless microVM.
RUN systemctl mask systemd-resolved.service || true

# init=/sbin/init lands here.
CMD ["/sbin/init"]
