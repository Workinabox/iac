#!/usr/bin/env bash
# WorkInABox host provisioning. Runs once on first boot via cloud-init.
# Config is read from /etc/wiab/provision.env (written by cloud-init).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

set -a
. /etc/wiab/provision.env
set +a

log() { echo "[wiab-provision] $*"; }

# Pin the firecracker + jailer release so the demo boots a known-good VMM (never `latest`).
# Bump deliberately after testing a new upstream release.
FC_VERSION="v1.10.1"
NATS_VERSION="v2.14.4"

# ---------------------------------------------------------------------------
# 1. Packages
# ---------------------------------------------------------------------------
log "installing packages"
# Wait for the apt/dpkg lock rather than aborting (unattended-upgrades runs at boot).
apt-get -o DPkg::Lock::Timeout=300 update -y
apt-get -o DPkg::Lock::Timeout=300 install -y --no-install-recommends \
  ca-certificates curl jq tar coreutils ufw \
  nginx certbot python3-certbot-nginx \
  qemu-kvm libvirt-daemon-system libvirt-clients bridge-utils cpu-checker \
  e2fsprogs \
  libssl3 libopus0 \
  postgresql
update-ca-certificates || true

# ---------------------------------------------------------------------------
# 2. KVM + Firecracker  (nested-virt gate)
# ---------------------------------------------------------------------------
if [ ! -e /dev/kvm ]; then
  log "FATAL: /dev/kvm absent — nested virtualization is not active on this VM"
  exit 1
fi
log "/dev/kvm present"
kvm-ok || true

# Verify a downloaded file against a pinned SHA-256. The digests below are pinned in this
# repository rather than fetched alongside the artifact: a checksum served from the same host
# as the file it describes proves the download was not corrupted, not that it is the file we
# intended. Bump these whenever the matching *_VERSION above changes — a mismatch is a hard
# failure, which is the point.
verify_sha256() {
  local file="$1" expected="$2" actual
  actual="$(sha256sum "$file" | awk '{print $1}')"
  if [ "$actual" != "$expected" ]; then
    log "FATAL: checksum mismatch for ${file}"
    log "FATAL:   expected ${expected}"
    log "FATAL:   actual   ${actual}"
    exit 1
  fi
  log "verified $(basename "$file") sha256"
}

# firecracker v1.10.1 release assets (upstream .sha256.txt).
FC_SHA256_x86_64="36112969952b0e34fadcfca769d48a55dc22cbba99af17e02bd0e24fc35adc77"
FC_SHA256_aarch64="9e3641071de140979afaac0c52fdc107baeba398bdb5709c12f77ee469207fcd"
# nats-server v2.14.4 release assets (upstream SHA256SUMS).
NATS_SHA256_amd64="20f9d6a199560f243610908bcccea2e27e9f47213242d1c609ca46d1d73e91ea"
NATS_SHA256_arm64="2143f4317ac8e1dd42793c912fa09b405c7036ba181b2a3002b74501d13562b0"

ARCH="$(uname -m)"
FC_TAG="${FC_VERSION}"
log "installing firecracker ${FC_TAG} (${ARCH}) [pinned]"
curl -fsSL -o /tmp/firecracker.tgz \
  "https://github.com/firecracker-microvm/firecracker/releases/download/${FC_TAG}/firecracker-${FC_TAG}-${ARCH}.tgz"
# firecracker and jailer run as the VMM for every sandbox, so a tampered tarball is arbitrary
# code at the host's trust boundary — the highest-value artifact on this machine to verify.
eval "fc_expected=\${FC_SHA256_${ARCH}:-}"
if [ -z "${fc_expected}" ]; then
  log "FATAL: no pinned firecracker checksum for architecture ${ARCH}"
  exit 1
fi
verify_sha256 /tmp/firecracker.tgz "${fc_expected}"
tar -xzf /tmp/firecracker.tgz -C /tmp
install -m 0755 "/tmp/release-${FC_TAG}-${ARCH}/firecracker-${FC_TAG}-${ARCH}" /usr/local/bin/firecracker
# jailer ships in the same tarball; it runs firecracker chrooted/unprivileged (§5).
if [ -f "/tmp/release-${FC_TAG}-${ARCH}/jailer-${FC_TAG}-${ARCH}" ]; then
  install -m 0755 "/tmp/release-${FC_TAG}-${ARCH}/jailer-${FC_TAG}-${ARCH}" /usr/local/bin/jailer
fi
firecracker --version

# vsock host support: the agent<->backend channel needs the host vhost_vsock module.
# Load it now and on every boot.
log "loading vhost_vsock kernel module"
modprobe vhost_vsock || log "WARNING: modprobe vhost_vsock failed (loaded later on reboot)"
echo 'vhost_vsock' > /etc/modules-load.d/wiab-vhost-vsock.conf

log "firecracker microVM boot smoke test"
mkdir -p /opt/wiab/fc-test
curl -fsSL -o /opt/wiab/fc-test/vmlinux "${WIAB_FC_KERNEL_URL}"
curl -fsSL -o /opt/wiab/fc-test/rootfs.ext4 "${WIAB_FC_ROOTFS_URL}"
cat > /opt/wiab/fc-test/config.json <<'JSON'
{
  "boot-source": {
    "kernel_image_path": "/opt/wiab/fc-test/vmlinux",
    "boot_args": "console=ttyS0 reboot=k panic=1 pci=off"
  },
  "drives": [
    {
      "drive_id": "rootfs",
      "path_on_host": "/opt/wiab/fc-test/rootfs.ext4",
      "is_root_device": true,
      "is_read_only": true
    }
  ],
  "machine-config": { "vcpu_count": 1, "mem_size_mib": 128 }
}
JSON
# A booted guest kernel prints its "Linux version ..." banner over ttyS0;
# seeing it proves KVM actually executed guest code (true nested virt).
timeout 30 firecracker --no-api --config-file /opt/wiab/fc-test/config.json \
  > /opt/wiab/fc-test/console.log 2>&1 || true
if grep -qi "Linux version" /opt/wiab/fc-test/console.log; then
  log "firecracker smoke test PASSED (guest kernel booted under KVM)"
else
  log "FATAL: firecracker guest kernel did not boot — see /opt/wiab/fc-test/console.log"
  exit 1
fi

# ---------------------------------------------------------------------------
# 2b. microVM host networking (guest side is set up per-VM by the runtime later)
#     Firecracker microVMs each get a tap device on the ${WIAB_MICROVM_SUBNET} range
#     (taps are created by the VM runtime at launch — see docs/SANDBOX_VM.md). Here we
#     do the one-time host setup: enable IPv4 forwarding and NAT-masquerade that range
#     out the primary interface so guests can reach the network.
# ---------------------------------------------------------------------------
log "configuring microVM host networking for ${WIAB_MICROVM_SUBNET}"
echo 'net.ipv4.ip_forward=1' > /etc/sysctl.d/99-wiab-microvm.conf
sysctl --system >/dev/null

# Forwarding stays DROP by default; the explicit rules below decide what a guest may reach.
# A guest runs agent-controlled code — that is the entire point of the sandbox — so an
# ACCEPT-all forward policy hands it the host's own services and every machine on the LAN,
# which is exactly the isolation the microVMs exist to provide.
sed -i 's/^DEFAULT_FORWARD_POLICY=.*/DEFAULT_FORWARD_POLICY="DROP"/' /etc/default/ufw

# Masquerade the microVM subnet out the default-route interface, and confine what it may
# reach. Idempotent via a marker; ufw applies the block when it is (re)enabled in section 9.
MICROVM_IFACE="$(ip route show default | awk '{print $5; exit}')"
MICROVM_HOST_IP="$(ip -4 addr show "${MICROVM_IFACE}" 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2); print $2; exit}')"
if [ -n "${MICROVM_IFACE}" ] && ! grep -q '# wiab-microvm-nat' /etc/ufw/before.rules; then
  tmp="$(mktemp)"
  cat > "$tmp" <<RULES
# wiab-microvm-nat: NAT masquerade for Firecracker microVMs
*nat
:POSTROUTING ACCEPT [0:0]
-A POSTROUTING -s ${WIAB_MICROVM_SUBNET} -o ${MICROVM_IFACE} -j MASQUERADE
COMMIT

RULES
  cat /etc/ufw/before.rules >> "$tmp"
  mv "$tmp" /etc/ufw/before.rules
  log "microVM NAT masquerade added (out ${MICROVM_IFACE})"
fi

# Guest egress policy. Order matters: the denies come before the allow, and the allow is the
# only thing that lets a guest out at all now that the policy is DROP.
#
# Established traffic first, so replies to connections the host or LAN initiated still return.
# Then: no guest may reach this host's primary address (backend, Postgres, NATS, SSH), no guest
# may reach private address space (the rest of the LAN), and no guest may reach another guest —
# 172.16.0.0/12 covers the microVM subnet itself, so sandboxes are isolated from each other too.
# 169.254.0.0/16 blocks link-local, which is where cloud metadata services live. Everything
# else — the public internet, which agents legitimately need for package installs and API
# calls — is allowed out.
#
# Scope, so the next reader is not misled: these are FORWARD rules, so they govern *routed*
# traffic. A guest reaching the host on its own tap gateway address is INPUT, governed by ufw's
# default-deny-incoming plus whatever section 9 opens — which is why SSH there is restricted to
# an admin CIDR rather than left open to any source.
if ! grep -q '# wiab-microvm-forward' /etc/ufw/before.rules; then
  tmp="$(mktemp)"
  # shellcheck disable=SC2016
  awk -v subnet="${WIAB_MICROVM_SUBNET}" -v hostip="${MICROVM_HOST_IP}" '
    /^# End required lines/ {
      print
      print ""
      print "# wiab-microvm-forward: confine Firecracker guests (agent-controlled code)"
      print "-A ufw-before-forward -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
      if (hostip != "") {
        print "-A ufw-before-forward -s " subnet " -d " hostip " -j DROP"
      }
      print "-A ufw-before-forward -s " subnet " -d 10.0.0.0/8 -j DROP"
      print "-A ufw-before-forward -s " subnet " -d 172.16.0.0/12 -j DROP"
      print "-A ufw-before-forward -s " subnet " -d 192.168.0.0/16 -j DROP"
      print "-A ufw-before-forward -s " subnet " -d 169.254.0.0/16 -j DROP"
      print "-A ufw-before-forward -s " subnet " -j ACCEPT"
      next
    }
    { print }
  ' /etc/ufw/before.rules > "$tmp"
  if grep -q '# wiab-microvm-forward' "$tmp"; then
    mv "$tmp" /etc/ufw/before.rules
    log "microVM forward policy: egress allowed, host and RFC1918 denied"
  else
    rm -f "$tmp"
    log "WARNING: could not insert microVM forward rules (no '# End required lines' anchor);"
    log "WARNING: guests are DROPped by default — add the rules manually before using sandboxes"
  fi
fi

# ---------------------------------------------------------------------------
# 3. wiab system user + microVM privileges
# ---------------------------------------------------------------------------
# Group created explicitly rather than relying on useradd's USERGROUPS_ENAB default: the
# secrets file below is chgrp'd to it, and a missing group there would fail the provision.
getent group wiab >/dev/null || groupadd --system wiab
id wiab >/dev/null 2>&1 || useradd --system --gid wiab --no-create-home --shell /usr/sbin/nologin wiab

# The backend (running as wiab) needs /dev/kvm to launch Firecracker microVMs.
usermod -aG kvm wiab

# Privileged microVM control helper: the jail chroot (and its firecracker API socket) is owned by
# the jail uid, so the backend (wiab) can't send the VM a graceful shutdown, signal it, or delete
# its jail dir. This tiny root helper does exactly those, only for a validated VM id + its own jail
# path — so wiab gets VM control without broad privilege.
cat > /usr/local/bin/wiab-vmm-ctl <<'EOF'
#!/usr/bin/env bash
# WorkInABox microVM control helper — runs as root via the scoped wiab-vmm sudoers.
set -euo pipefail
id="${1:-}"; action="${2:-}"
[[ "$id" =~ ^VM-[0-9]+$ ]] || { echo "wiab-vmm-ctl: invalid vm id" >&2; exit 2; }
sock="/srv/jailer/firecracker/${id}/root/firecracker.sock"
case "$action" in
  ctrl-alt-del)
    [ -S "$sock" ] || { echo "wiab-vmm-ctl: no api socket for ${id}" >&2; exit 1; }
    curl -fsS --unix-socket "$sock" -X PUT http://localhost/actions \
      -H 'Content-Type: application/json' -d '{"action_type":"SendCtrlAltDel"}' ;;
  kill)
    pkill -TERM -f "firecracker --id ${id}" 2>/dev/null || true
    sleep 2
    pkill -KILL -f "firecracker --id ${id}" 2>/dev/null || true ;;
  cleanup)
    # Remove the jail chroot on shutdown; jailer chowns it to the jail uid, so the backend
    # (wiab) can't delete it and each stopped VM would otherwise leak its ~GB overlay.
    rm -rf "/srv/jailer/firecracker/${id}" 2>/dev/null || true ;;
  *) echo "wiab-vmm-ctl: unknown action '${action}'" >&2; exit 2 ;;
esac
EOF
chmod 0755 /usr/local/bin/wiab-vmm-ctl

# Locked-down sudoers: wiab may run ONLY the jailer (which launches firecracker chrooted +
# unprivileged), `ip` (per-VM tap creation), and wiab-vmm-ctl (graceful stop / kill of a jailed
# VM), passwordless. Nothing else. Validate with visudo before installing so a bad file can't lock
# sudo.
cat > /etc/sudoers.d/wiab-vmm <<'EOF'
# WorkInABox VMM privileges — jailer + ip + the microVM control helper only.
wiab ALL=(root) NOPASSWD: /usr/local/bin/jailer, /usr/sbin/ip, /bin/ip, /usr/local/bin/wiab-vmm-ctl
EOF
chmod 0440 /etc/sudoers.d/wiab-vmm
visudo -cf /etc/sudoers.d/wiab-vmm

# Jail base dir the VM runtime chroots under: the backend (running as wiab) creates and populates
# a per-VM <base>/firecracker/<id>/root chroot here, so wiab must own it.
install -d -o wiab -g wiab -m 0755 /srv/jailer

# ---------------------------------------------------------------------------
# 4. Local PostgreSQL (persistence backend)
# ---------------------------------------------------------------------------
log "configuring local postgresql"
systemctl enable --now postgresql
# Role + database (idempotent). The password is NOT set here: it does not travel in cloud-init
# user-data, which is readable by anyone with XO/pool access and is stored in Terraform state.
# `null_resource.provision_db` sets it over SSH once this finishes. The role exists without a
# password until then, and nothing can authenticate as it in the meantime.
sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='wiab'" | grep -q 1 \
  || sudo -u postgres psql -c "CREATE ROLE wiab LOGIN"
sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='wiab'" | grep -q 1 \
  || sudo -u postgres createdb -O wiab wiab

# ---------------------------------------------------------------------------
# 4b. NATS (message broker between the backend and its agent teams)
# ---------------------------------------------------------------------------
# Bound to loopback: the backend and the agent containers are on this host, and the
# broker carries work assignments and team control messages. Do not expose it without
# adding authentication first.
NATS_ARCH="$(dpkg --print-architecture)"   # amd64 | arm64, matching the release naming
log "installing nats-server ${NATS_VERSION} (${NATS_ARCH}) [pinned]"
curl -fsSL -o /tmp/nats-server.tar.gz \
  "https://github.com/nats-io/nats-server/releases/download/${NATS_VERSION}/nats-server-${NATS_VERSION}-linux-${NATS_ARCH}.tar.gz"
eval "nats_expected=\${NATS_SHA256_${NATS_ARCH}:-}"
if [ -z "${nats_expected}" ]; then
  log "FATAL: no pinned nats-server checksum for architecture ${NATS_ARCH}"
  exit 1
fi
verify_sha256 /tmp/nats-server.tar.gz "${nats_expected}"
tar -xzf /tmp/nats-server.tar.gz -C /tmp
install -m 0755 "/tmp/nats-server-${NATS_VERSION}-linux-${NATS_ARCH}/nats-server" /usr/local/bin/nats-server
nats-server --version

# JetStream on, so a queued issue survives a broker restart. Store under /var/lib.
install -d -o wiab -g wiab /var/lib/wiab-nats
cat > /etc/nats-server.conf <<'EOF'
host: 127.0.0.1
port: 4222
http: 127.0.0.1:8222
jetstream {
  store_dir: /var/lib/wiab-nats
}
EOF

cat > /etc/systemd/system/nats.service <<'EOF'
[Unit]
Description=NATS message broker (wiab)
After=network-online.target
Wants=network-online.target

[Service]
User=wiab
ExecStart=/usr/local/bin/nats-server -c /etc/nats-server.conf
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now nats

# ---------------------------------------------------------------------------
# 5. Backend env + systemd service (binary installed by wiab-deploy below)
# ---------------------------------------------------------------------------
mkdir -p /etc/wiab
# The env file holds the DB password, the Resend key and both OIDC client secrets, and it is
# read by the wiab service as root before dropping to User=wiab. Create it 0640 root:wiab
# *before* writing, so the secrets are never briefly world-readable: a later chmod leaves a
# window, and `tee -a` from the Terraform provisioner preserves whatever mode it finds.
install -m 0640 -o root -g wiab /dev/null /etc/wiab/wiab.env
# Model env vars (WIAB_DATA_DIR + per-role WIAB_<ROLE>_ENABLED/_MODEL_FILE) are synced into
# wiab.env by wiab-deploy, which also fetches the model files. Keep them out of here.
cat > /etc/wiab/wiab.env <<EOF
WIAB_MEDIASOUP_LISTEN_IP=0.0.0.0
WIAB_MEDIASOUP_ANNOUNCED_ADDRESS=${WIAB_ANNOUNCED_ADDRESS}
WIAB_MEDIASOUP_MIN_PORT=${WIAB_MEDIASOUP_MIN_PORT:-40000}
WIAB_MEDIASOUP_MAX_PORT=${WIAB_MEDIASOUP_MAX_PORT:-40999}
WIAB_PERSISTENCE=postgres
WIAB_FIRECRACKER_ENABLED=1
WIAB_NATS_ENABLED=1
WIAB_NATS_URL=nats://127.0.0.1:4222
EOF

cat > /etc/systemd/system/wiab.service <<'EOF'
[Unit]
Description=WorkInABox backend (wiab)
# nats.service, not Requires: the backend serves HTTP without the broker; publishing
# simply fails until nats is up.
After=network-online.target nats.service
Wants=network-online.target

[Service]
User=wiab
# kvm group for /dev/kvm (Firecracker microVM launch, §5). NoNewPrivileges must stay OFF:
# the backend uses sudo (the scoped wiab-vmm rule) to run jailer + ip.
SupplementaryGroups=kvm
EnvironmentFile=/etc/wiab/wiab.env
ExecStart=/usr/local/bin/wiab
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable wiab   # started by wiab-deploy once the binary is installed

# ---------------------------------------------------------------------------
# 5. Frontend release dir (content installed by wiab-deploy below)
# ---------------------------------------------------------------------------
mkdir -p /var/www/wiab-releases

# ---------------------------------------------------------------------------
# 6. nginx — serve SPA, proxy /api to backend (prefix-stripped), WS upgrade
# ---------------------------------------------------------------------------
cat > /etc/nginx/conf.d/wiab-upgrade.conf <<'EOF'
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}
EOF

cat > /etc/nginx/sites-available/wiab <<'EOF'
server {
    listen 80;
    listen [::]:80;
    server_name __DOMAIN__;

    root /var/www/wiab;
    index index.html;

    location / {
        try_files $uri $uri/ /index.html;
    }

    # Trailing slash on proxy_pass strips the /api prefix:
    #   /api/works  -> https://127.0.0.1:8080/works
    #   /api/signal -> https://127.0.0.1:8080/signal  (WebSocket)
    # The backend serves HTTPS (self-signed); skip upstream verification on the localhost hop.
    location /api/ {
        proxy_pass https://127.0.0.1:8080/;
        proxy_ssl_verify off;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
        # The backend rate-limits per client address and reads it from this header, taking the
        # first value in the list. $proxy_add_x_forwarded_for *appends* to whatever the client
        # sent, leaving a client-chosen address in front — so anyone could rotate the header and
        # get a fresh bucket per request. Overwrite with the address nginx actually saw.
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
EOF
sed -i "s/__DOMAIN__/${WIAB_DOMAIN}/g" /etc/nginx/sites-available/wiab
ln -sf /etc/nginx/sites-available/wiab /etc/nginx/sites-enabled/wiab
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl reload nginx

# ---------------------------------------------------------------------------
# 7. Deploy backend + frontend at the pinned versions and fetch the model set
#    (installs binary/libs, syncs model env into wiab.env, azcopy-fetches enabled
#    models, starts wiab, populates /var/www/wiab). Same script used for later updates.
# ---------------------------------------------------------------------------
# Only when the blob URLs are present. They carry Azure SAS tokens, so they are pushed over
# SSH by `null_resource.deploy_app` rather than baked into cloud-init — which then runs this
# same script. On a first boot they are absent and the deploy is simply deferred to that step.
if [ -n "${WIAB_MODELS_URL:-}" ] && [ -n "${WIAB_IMAGES_URL:-}" ]; then
  wiab-deploy --backend "${WIAB_BACKEND_VERSION}" --frontend "${WIAB_FRONTEND_VERSION}"
else
  log "blob URLs not present yet; deferring wiab-deploy to the Terraform deploy step"
fi

# ---------------------------------------------------------------------------
# 8. TLS via Let's Encrypt (DNS-01, applied out-of-band by `wiab-cert`)
# ---------------------------------------------------------------------------
# The demo host has no inbound port 80, so certbot's HTTP-01 challenge cannot work here.
# TLS is obtained over the DNS-01 challenge by the `wiab-cert` helper, which is interactive
# (one.com has no API, so the challenge TXT record is added by hand) and therefore cannot run
# during unattended provisioning. If a certificate already exists (e.g. this is a re-provision
# of a box that had one), re-attach it to nginx; otherwise leave the site HTTP-only and point
# the operator at the helper.
if [ -d "/etc/letsencrypt/live/${WIAB_DOMAIN}" ]; then
  log "existing certificate found; installing into nginx"
  certbot install --nginx --cert-name "${WIAB_DOMAIN}" --redirect -n || \
    log "WARNING: certbot install failed; run 'sudo wiab-cert' to reconfigure TLS"
else
  log "no certificate yet; site is HTTP-only. To enable TLS (DNS-01), run: sudo wiab-cert"
fi

# ---------------------------------------------------------------------------
# 9. Firewall
# ---------------------------------------------------------------------------
# SSH. Restricted to an admin CIDR when one is configured; the demo host's example
# announced_address is a public IP, so port 22 may well be reachable from the internet.
if [ -n "${WIAB_SSH_ADMIN_CIDR:-}" ]; then
  ufw allow from "${WIAB_SSH_ADMIN_CIDR}" to any port 22 proto tcp comment 'SSH (admin)'
  log "SSH restricted to ${WIAB_SSH_ADMIN_CIDR}"
else
  ufw allow OpenSSH
  log "WARNING: ssh_admin_cidr is unset, so SSH accepts connections from any source."
  log "WARNING: set it in terraform.tfvars to restrict port 22 to your network."
fi

ufw allow 'Nginx Full'

# WebRTC media. The backend now pins its transport range (WIAB_MEDIASOUP_MIN_PORT/MAX_PORT,
# default 40000-40999), so this opens ~1,000 ports rather than the ~50,000 an unbounded
# mediasoup range used to require. Keep the two in step: a mismatch shows up as media that
# negotiates and then carries no audio.
ufw allow "${WIAB_MEDIASOUP_MIN_PORT:-40000}:${WIAB_MEDIASOUP_MAX_PORT:-40999}/udp" comment 'WebRTC media (mediasoup)'
ufw --force enable

log "provisioning complete"
