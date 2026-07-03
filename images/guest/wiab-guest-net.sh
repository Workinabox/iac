#!/usr/bin/env bash
# WorkInABox guest NIC bring-up.
#
# The host passes a static address on the kernel command line using the standard
# Linux `ip=` boot argument, e.g.:
#
#   ip=172.16.0.5::172.16.0.1:255.255.255.0::eth0:off
#      ^client    ^gw        ^netmask       ^dev ^autoconf
#
# The kernel's built-in IP autoconfiguration already applies this address to the
# interface at boot, so in the common case this script only has to make sure the
# link is up. It re-parses `ip=` defensively and (re)applies the address/route if
# the kernel did not, so the guest is reachable over virtio-net either way.
#
# Intentionally minimal: no DHCP, no netplan, no NetworkManager (headless microVM).
set -euo pipefail

log() { echo "[wiab-guest-net] $*"; }

# --- parse ip= from the kernel cmdline -------------------------------------
CMDLINE="$(cat /proc/cmdline)"
IP_ARG=""
for tok in $CMDLINE; do
  case "$tok" in
    ip=*) IP_ARG="${tok#ip=}" ;;
  esac
done

if [ -z "$IP_ARG" ]; then
  log "no ip= on kernel cmdline; bringing up eth0 with link only"
  ip link set dev eth0 up || true
  exit 0
fi

# ip=<client-ip>:<server-ip>:<gw>:<netmask>:<hostname>:<device>:<autoconf>:...
IFS=':' read -r CLIENT_IP _SERVER_IP GATEWAY NETMASK HOSTNAME DEVICE _AUTOCONF _REST <<EOF
$IP_ARG
EOF

DEVICE="${DEVICE:-eth0}"
log "cmdline ip=: dev=$DEVICE client=$CLIENT_IP gw=$GATEWAY netmask=$NETMASK"

# Bring the link up first (kernel autoconf leaves it up, but be explicit).
ip link set dev "$DEVICE" up

# If the kernel already configured the address (autoconf), we're done. Otherwise
# apply it ourselves.
if [ -n "$CLIENT_IP" ] && ! ip -4 addr show dev "$DEVICE" | grep -q "inet ${CLIENT_IP}/"; then
  PREFIX=24
  if [ -n "${NETMASK:-}" ]; then
    # Convert dotted-quad netmask to a prefix length.
    PREFIX=0
    for octet in ${NETMASK//./ }; do
      while [ "$octet" -gt 0 ]; do
        PREFIX=$((PREFIX + (octet & 1)))
        octet=$((octet >> 1))
      done
    done
  fi
  log "applying ${CLIENT_IP}/${PREFIX} to $DEVICE"
  ip -4 addr add "${CLIENT_IP}/${PREFIX}" dev "$DEVICE" || true
fi

if [ -n "${GATEWAY:-}" ] && ! ip -4 route show default | grep -q "via ${GATEWAY} "; then
  log "adding default route via ${GATEWAY}"
  ip -4 route add default via "$GATEWAY" dev "$DEVICE" || true
fi

if [ -n "${HOSTNAME:-}" ]; then
  hostname "$HOSTNAME" || true
fi

# --- static DNS -------------------------------------------------------------
# systemd-resolved is masked in the base image, so nothing else writes /etc/resolv.conf.
# Point the guest at a public resolver so name resolution works over the NAT'd link.
# (On the overlay root /etc/resolv.conf is writable — writes land on the per-instance upper.)
log "writing static /etc/resolv.conf (nameserver 1.1.1.1)"
printf 'nameserver 1.1.1.1\n' > /etc/resolv.conf || true

log "network ready"
