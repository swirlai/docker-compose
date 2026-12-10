#!/usr/bin/env bash
#
# Creates a self-signed certificate for this SWIRL deployment, where
# scripts/swirl-service.sh looks for an owned certificate (USE_CERT=true):
#   nginx/certificates/ssl/<SWIRL_FQDN>/ssl_certificate.crt
#   nginx/certificates/ssl/<SWIRL_FQDN>/ssl_certificate_key.key
#
# For testing only: browsers and API clients do not trust a self-signed
# certificate.
#
# Usage: scripts/install-self-signed.sh [host-name]
#   Without a host name, SWIRL_FQDN from .env is used.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALLATION_DIR="$(dirname "$SCRIPT_DIR")"

SWIRL_FQDN="${1:-}"
if [ -z "$SWIRL_FQDN" ] && [ -f "$INSTALLATION_DIR/.env" ]; then
  # Read the one value; .env is not run as a script here.
  SWIRL_FQDN="$(grep -E '^SWIRL_FQDN=' "$INSTALLATION_DIR/.env" | tail -n 1 | cut -d= -f2- | tr -d "\"'" || true)"
fi
if [ -z "$SWIRL_FQDN" ]; then
  echo "Usage: $0 [host-name]   (or set SWIRL_FQDN in $INSTALLATION_DIR/.env)" >&2
  exit 1
fi

SSL_DIR="${INSTALLATION_DIR}/nginx/certificates/ssl/${SWIRL_FQDN}"

# The key is this deployment's private key: its owner only, from the start.
umask 077
mkdir -p "${SSL_DIR}"

openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout "${SSL_DIR}/ssl_certificate_key.key" \
  -out "${SSL_DIR}/ssl_certificate.crt" \
  -subj "/CN=${SWIRL_FQDN}" \
  -addext "subjectAltName=DNS:${SWIRL_FQDN}"

chmod 600 "${SSL_DIR}/ssl_certificate_key.key"
chmod 644 "${SSL_DIR}/ssl_certificate.crt"
chmod 755 "${INSTALLATION_DIR}/nginx/certificates" "${INSTALLATION_DIR}/nginx/certificates/ssl" "${SSL_DIR}"

openssl x509 -in "${SSL_DIR}/ssl_certificate.crt" -noout -subject -issuer -dates
echo "----"
openssl x509 -in "${SSL_DIR}/ssl_certificate.crt" -noout -ext subjectAltName
