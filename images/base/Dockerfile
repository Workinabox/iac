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

# --- guest boot units -------------------------------------------------------
# Network bring-up script + unit (configures the NIC from the kernel cmdline ip=).
COPY guest/wiab-guest-net.sh /usr/local/sbin/wiab-guest-net.sh
COPY guest/wiab-guest-net.service /etc/systemd/system/wiab-guest-net.service
RUN chmod 0755 /usr/local/sbin/wiab-guest-net.sh

# sshd needs its runtime dir; enable it plus our net unit for boot.
RUN mkdir -p /run/sshd \
 && systemctl enable ssh \
 && systemctl enable wiab-guest-net.service

# Firecracker has no real-time clock backend some services expect; keep the boot
# lean and predictable for a headless microVM.
RUN systemctl mask systemd-resolved.service || true

# init=/sbin/init lands here.
CMD ["/sbin/init"]
