#!/usr/bin/env bash
#
# Generate a self-signed TLS certificate for the Camote OS portal.
#
# Used by install_dev.sh when CAMOTE_TLS=1, but also runnable by hand to
# (re)issue the cert. Idempotent: skips if a cert already exists unless
# CAMOTE_TLS_FORCE=1.
#
#   gen_tls_cert.sh [CERT_DIR] [PRIMARY_HOSTNAME]
#
# Defaults: CERT_DIR=/opt/camote/state/tls, PRIMARY_HOSTNAME=camote
#
set -euo pipefail

CERT_DIR="${1:-/opt/camote/state/tls}"
PRIMARY_HOST="${2:-${CAMOTE_HOSTNAME:-camote}}"
FORCE="${CAMOTE_TLS_FORCE:-0}"

CERT="${CERT_DIR}/cert.pem"
KEY="${CERT_DIR}/key.pem"

if ! command -v openssl >/dev/null 2>&1; then
  printf 'ERROR: openssl not found; cannot generate TLS certificate.\n' >&2
  exit 1
fi

mkdir -p "${CERT_DIR}"

if [ -f "${CERT}" ] && [ -f "${KEY}" ] && [ "${FORCE}" != "1" ]; then
  printf 'TLS certificate already present: %s (set CAMOTE_TLS_FORCE=1 to regenerate)\n' "${CERT}"
  exit 0
fi

# SANs so the cert validates via camote.local, the hostname, and loopback.
SAN="DNS:camote.local,DNS:${PRIMARY_HOST},DNS:${PRIMARY_HOST}.local,DNS:localhost,IP:127.0.0.1,IP:::1"

openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout "${KEY}" -out "${CERT}" \
  -subj "/CN=camote.local/O=Camote OS" \
  -addext "subjectAltName=${SAN}"

chmod 600 "${KEY}"
chmod 644 "${CERT}"

printf 'Generated self-signed TLS certificate:\n  cert: %s\n  key:  %s\n  SAN:  %s\n' \
  "${CERT}" "${KEY}" "${SAN}"
