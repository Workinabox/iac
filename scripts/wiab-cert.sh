#!/usr/bin/env bash
# Obtains (or renews) the Let's Encrypt certificate for the demo host over the DNS-01
# challenge, then installs it into nginx (adds the :443 server + the 80->443 redirect).
#
# Why DNS-01 and why manual: the box has no inbound port 80, so certbot's HTTP-01 challenge
# cannot work. DNS for workinabox.ai is hosted at one.com, which exposes no API certbot can
# drive, so the challenge TXT record is added by hand. That also means renewal is manual —
# certbot's timer cannot run this unattended. Rerun this script before the cert expires.
#
# Usage: sudo wiab-cert
# Must run as root (certbot writes /etc/letsencrypt and edits nginx).
set -euo pipefail

set -a
. /etc/wiab/provision.env
set +a

log() { echo "[wiab-cert] $*"; }

if [ "$(id -u)" -ne 0 ]; then
  echo "wiab-cert: must run as root (try: sudo wiab-cert)" >&2
  exit 1
fi

: "${WIAB_DOMAIN:?WIAB_DOMAIN not set in /etc/wiab/provision.env}"
: "${WIAB_LETSENCRYPT_EMAIL:?WIAB_LETSENCRYPT_EMAIL not set in /etc/wiab/provision.env}"

cat <<EOF

  Obtaining a certificate for ${WIAB_DOMAIN} via the DNS-01 challenge.

  certbot will pause and print a TXT record to create. In the one.com DNS panel for
  workinabox.ai, add:

      host:   _acme-challenge.demo
      type:   TXT
      value:  <the string certbot shows below>

  Wait ~1-2 minutes for it to propagate, then press Enter to let certbot verify.
  The value is different every time you run this.

EOF

# certonly obtains/renews the cert only; the nginx install is a separate step so a failed
# challenge never touches the running nginx config.
certbot certonly --manual --preferred-challenges dns \
  -d "${WIAB_DOMAIN}" \
  -m "${WIAB_LETSENCRYPT_EMAIL}" \
  --agree-tos --no-eff-email

# Inject `listen 443 ssl` + the certificate paths + a 80->443 redirect into the existing
# server block. Idempotent: re-running just points it at the current cert.
certbot install --nginx --cert-name "${WIAB_DOMAIN}" --redirect -n

log "TLS installed into nginx and reloaded."

# Surface the expiry and the manual-renewal reminder at the moment of issuance, read back
# from certbot's own record so the date is authoritative.
EXPIRY="$(certbot certificates --cert-name "${WIAB_DOMAIN}" 2>/dev/null \
  | sed -n 's/.*Expiry Date: \([0-9-]*\).*/\1/p' | head -n1)"
if [ -n "${EXPIRY}" ]; then
  log "certificate valid until ${EXPIRY}."
fi
log "Manual cert — it does NOT auto-renew. Rerun 'sudo wiab-cert' before it expires."
