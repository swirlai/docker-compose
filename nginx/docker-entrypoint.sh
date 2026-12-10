#!/bin/sh
#
# nginx-entrypoint.sh
#
# Function:
# ----------
# Generates the active Nginx configuration from a template, starts Nginx in
# the foreground and, when Certbot manages the certificate, reloads Nginx
# when Certbot says a certificate was issued or renewed.
#
# Behavior:
# ---------
# - Performs environment variable substitution on nginx.template
#   (currently SWIRL_FQDN).
# - Writes the rendered configuration to /etc/nginx/nginx.conf.
# - With USE_TLS=true and USE_CERT=false, watches the reload signal that the
#   certbot container writes (/var/run/certbot/nginx-reload). On a signal:
#     1. If the certificate exists, the TLS template is used from then on.
#     2. The configuration is rendered again and checked (nginx -t).
#     3. Nginx is reloaded in place. A configuration that fails the check is
#        not put in place; Nginx keeps running on the one it has.
# - Starts Nginx with daemon mode disabled (container PID 1).
#
# Design Notes:
# -------------
# - No certificate is issued or renewed here: the certbot container does that.
# - Nginx reloads itself. An earlier version used a separate container with
#   access to the Docker socket for this; nothing in the stack needs the
#   Docker socket now.
#
# Troubleshooting:
# ----------------
# Reload not happening?
#   - Verify certbot wrote the signal:   ls -l ./certbot/run/nginx-reload
#   - Look for "[nginx-reload]" lines:   docker logs swirl_nginx
# TLS not activating?
#   - Verify the certificate is visible to Nginx:
#       docker exec swirl_nginx ls -l /etc/letsencrypt/live/$SWIRL_FQDN
# Safe manual reload:
#   - date > ./certbot/run/nginx-reload
#
# Intended Use:
# -------------
# Entry point for the nginx container.

set -e

ACTIVE_TEMPLATE="/etc/nginx/nginx.template"
TLS_TEMPLATE="/etc/nginx/nginx-template.tls"
ACTIVE_CONF="/etc/nginx/nginx.conf"
CANDIDATE_CONF="/etc/nginx/nginx.conf.candidate"
RELOAD_SIGNAL="/var/run/certbot/nginx-reload"
CERT_DIR="/etc/letsencrypt/live/${SWIRL_FQDN}"
POLL_SECONDS="${NGINX_RELOAD_POLL_SECONDS:-15}"

render() {
  # $1 template, $2 output
  envsubst '${SWIRL_FQDN}' < "$1" > "$2"
}

signal_stamp() {
  stat -c %Y "$RELOAD_SIGNAL" 2>/dev/null || echo "none"
}

reload_on_signal() {
  template="$ACTIVE_TEMPLATE"
  if [ -f "$TLS_TEMPLATE" ] && [ -f "$CERT_DIR/fullchain.pem" ] && [ -f "$CERT_DIR/privkey.pem" ]; then
    echo "[nginx-reload] certificate present; using the TLS template"
    template="$TLS_TEMPLATE"
  else
    echo "[nginx-reload] certificate not present; keeping the current template"
  fi

  render "$template" "$CANDIDATE_CONF"
  if nginx -t -c "$CANDIDATE_CONF"; then
    cp -f "$CANDIDATE_CONF" "$ACTIVE_CONF"
    nginx -s reload
    echo "[nginx-reload] nginx reloaded"
  else
    echo "[nginx-reload] the new configuration failed its check; nginx keeps the one it has"
  fi
  rm -f "$CANDIDATE_CONF"
}

watch_reload_signal() {
  last="$(signal_stamp)"
  echo "[nginx-reload] watching $RELOAD_SIGNAL every ${POLL_SECONDS}s"
  while sleep "$POLL_SECONDS"; do
    now="$(signal_stamp)"
    if [ "$now" != "$last" ]; then
      last="$now"
      echo "[nginx-reload] reload signal detected"
      # A failed reload must not end the watch.
      reload_on_signal || echo "[nginx-reload] reload failed; still watching"
    fi
  done
}

echo "Starting Envsubst"
render "$ACTIVE_TEMPLATE" "$ACTIVE_CONF"

if [ "${USE_TLS:-false}" = "true" ] && [ "${USE_CERT:-false}" != "true" ]; then
  watch_reload_signal &
fi

exec nginx -g 'daemon off;'
