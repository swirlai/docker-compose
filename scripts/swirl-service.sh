#!/bin/bash
#
# swirl-service.sh
#
# Purpose:
#   Host-side preflight and startup wrapper for the SWIRL Docker Compose stack.
#   Runs before any containers start. Prepares templates, selects Nginx mode,
#   starts optional dependencies, then executes `docker compose up`.
#
# Responsibilities:
#   - Ensure .env exists (copy from env.example on first run)
#   - Load configuration and shared helpers
#   - Stop any previously running stack containers
#   - Optionally start local Postgres first (db profile)
#   - Render/select the correct nginx.template based on TLS / cert mode:
#       * Notls template
#       * Bootstrap HTTP template (until cert exists)
#       * TLS template (certbot-managed or owned cert)
#   - Enable one-time setup job profile on first run
#   - Start the stack with the computed Compose profiles
#
# Notes:
#   - Certificate issuance and renewal are handled inside containers.
#   - This script only prepares host-mounted templates and directories.
#

set -e

# Stage label used in log output (safe default)
STAGE="${STAGE:-swirl-service}"

# Disable X11 for GUI apps to avoid DBUS-related issues
export DBUS_SESSION_BUS_ADDRESS=/dev/null

# Find full path to Docker binary
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export DOCKER_BIN="$(command -v docker)"

# Logging function
log() {
  echo "[$(date +%Y-%m-%dT%H:%M:%S) ${STAGE}] $1"
}

# Error logging function
error() {
  echo "[$(date +%Y-%m-%dT%H:%M:%S) ${STAGE} ERROR] $1"
}

# Ensure log directory exists and redirect output to log file
if [[ "$OSTYPE" == "darwin"* ]]; then
  LOG_DIR="$HOME/Library/Logs/swirl"
  log "Creating base log directory for MacOS: $LOG_DIR"
elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
  LOG_DIR="/var/log/swirl"
  log "Creating base log directory for Linux: $LOG_DIR"
else
  # Best-effort fallback
  LOG_DIR="${LOG_DIR:-/var/log/swirl}"
  log "Unknown OSTYPE '$OSTYPE'; using log directory: $LOG_DIR"
fi

mkdir -p "$LOG_DIR"
log "Log directory successfully created."
exec > >(tee -a "$LOG_DIR/swirl.log") 2>&1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
log "Script directory: $SCRIPT_DIR"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
log "Parent directory: $PARENT_DIR"

ENV_FILE="$PARENT_DIR/.env"
EXAMPLE_ENV_FILE="$PARENT_DIR/env.example"

# Create .env file from example if not present
if [ ! -f "$ENV_FILE" ]; then
  log ".env file does not exist. Copying $EXAMPLE_ENV_FILE to $ENV_FILE..."

  if [ -f "$EXAMPLE_ENV_FILE" ]; then
    cp "$EXAMPLE_ENV_FILE" "$ENV_FILE"
    chmod 600 "$ENV_FILE"
    log ".env file created successfully."
    # DS-5786: give this deployment its own Django SECRET_KEY. Without one in
    # .env, SWIRL runs on the key built into the image, which is the same in
    # every copy of SWIRL. Only a newly created .env gets one: changing the key
    # of a running deployment signs everyone out.
    if command -v openssl >/dev/null 2>&1; then
      __NEW_SECRET_KEY="$(openssl rand -hex 32)"
    else
      __NEW_SECRET_KEY="$(LC_ALL=C tr -dc 'a-f0-9' < /dev/urandom | head -c 64)"
    fi
    if [ "${#__NEW_SECRET_KEY}" -ge 64 ]; then
      printf '\n# Generated for this deployment on first run. Keep it; every SWIRL container reads it.\nSECRET_KEY="%s"\n' "$__NEW_SECRET_KEY" >> "$ENV_FILE"
      log "Generated a SECRET_KEY for this deployment in .env."
    else
      error "Could not generate a SECRET_KEY. Set SECRET_KEY in .env yourself (see env.example)."
    fi
    unset __NEW_SECRET_KEY
  else
    error "env.example file not found. Cannot create .env file."
    exit 1
  fi
else
  log ".env file already exists."
fi

# DS-5790: a .env that was written by hand (cp env.example .env, or cloud-init
# on a VM) has no SECRET_KEY either. If nothing of SWIRL has run on this machine
# yet, give it one now. A deployment that has already run keeps the key it is
# running on: changing it signs everyone out, so that is left to the operator.
if ! grep -Eq "^[[:space:]]*(export[[:space:]]+)?SECRET_KEY=[\"']?[^\"'[:space:]#]" "$ENV_FILE"; then
  __SWIRL_HAS_RUN=unknown
  if __SWIRL_VOLUMES="$("${DOCKER_BIN:-docker}" volume ls -q 2>/dev/null)" && \
     __SWIRL_CONTAINERS="$("${DOCKER_BIN:-docker}" ps -a --format '{{.Names}}' 2>/dev/null)"; then
    if printf '%s\n%s\n' "$__SWIRL_VOLUMES" "$__SWIRL_CONTAINERS" | grep -Eq '^(swirl_db_data|swirl_qdrant_data|swirl_seaweed_data|swirl_app)$'; then
      __SWIRL_HAS_RUN=yes
    else
      __SWIRL_HAS_RUN=no
    fi
  fi
  if [ "$__SWIRL_HAS_RUN" = "no" ]; then
    if command -v openssl >/dev/null 2>&1; then
      __NEW_SECRET_KEY="$(openssl rand -hex 32)"
    else
      __NEW_SECRET_KEY="$(LC_ALL=C tr -dc 'a-f0-9' < /dev/urandom | head -c 64)"
    fi
    if [ "${#__NEW_SECRET_KEY}" -ge 64 ]; then
      printf '\n# Generated for this deployment on first run. Keep it; every SWIRL container reads it.\nSECRET_KEY="%s"\n' "$__NEW_SECRET_KEY" >> "$ENV_FILE"
      log "Generated a SECRET_KEY for this deployment in .env (it had none, and SWIRL has not run here yet)."
    else
      error "Could not generate a SECRET_KEY. Set SECRET_KEY in .env yourself (see env.example)."
    fi
    unset __NEW_SECRET_KEY
  else
    log "WARNING: .env has no SECRET_KEY, so SWIRL runs on the key built into the image, which is the same in every copy of SWIRL. This deployment has run before, so none was generated: setting one signs everyone out once. See SECRET_KEY in env.example."
  fi
  unset __SWIRL_HAS_RUN __SWIRL_VOLUMES __SWIRL_CONTAINERS
fi

# .env holds the license, passwords, SECRET_KEY and tokens. Other users of this
# machine must not be able to read it: take away group and other access if an
# earlier version of the bundle, or a plain cp, left it open.
if [ -n "$(find "$ENV_FILE" -maxdepth 0 -perm -004 -o -maxdepth 0 -perm -040 2>/dev/null)" ]; then
  if chmod go-rwx "$ENV_FILE" 2>/dev/null; then
    log "Restricted $ENV_FILE to its owner (it was readable by other users of this machine)."
  else
    error "$ENV_FILE is readable by other users of this machine and could not be restricted. Run: chmod 600 $ENV_FILE"
  fi
fi

# Load environment variables from .env
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1090
source "$PARENT_DIR/scripts/swirl-shared.sh"

# Default boolean flags (avoid surprises if unset)
USE_LOCAL_POSTGRES="${USE_LOCAL_POSTGRES:-false}"
USE_NGINX="${USE_NGINX:-false}"
USE_TLS="${USE_TLS:-false}"
USE_CERT="${USE_CERT:-false}"

# Check Properly Configured Environment Variables
if [ -z "${SWIRL_FQDN:-}" ]; then
  error "SWIRL_FQDN is not set in .env file. Please set it to your domain name."
  exit 1
fi

if [ -z "${SWIRL_VERSION:-}" ] || [ -z "${TIKA_VERSION:-}" ]; then
  error "SWIRL_VERSION and TIKA_VERSION must both be set in .env file."
  exit 1
fi
if [ "${MCP_ENABLED:-false}" = "true" ] && [ -z "${SWIRL_MCP_TOKEN:-}" ]; then
  error "MCP_ENABLED is true but SWIRL_MCP_TOKEN is not set in .env file."
  exit 1
fi

COMPOSE_FILE="$PARENT_DIR/docker-compose.yml"

# Stop previously running SWIRL containers
log "Stopping any SWIRL containers from previous run"
"${DOCKER_BIN}" compose -f "$COMPOSE_FILE" --profile all stop

# Conditionally add local Postgres
if [ "$USE_LOCAL_POSTGRES" = "true" ]; then
  log "Local Postgres is enabled. Starting service."
  (COMPOSE_PROFILES=db "${DOCKER_BIN}" compose -f "$COMPOSE_FILE" up --pull never -d)
  log "Started local Postgres service."
  sleep 15
fi

# Conditionally add Nginx and Certbot
if [ "$USE_NGINX" = "true" ]; then
  if [ "$USE_TLS" = "true" ]; then
    if [ "$USE_CERT" = "false" ]; then
      log "TLS enabled with Certbot. Selecting Nginx template (cert issuance/renewal handled by certbot container)."

      TEMPLATE_FILE="$PARENT_DIR/nginx/nginx-template.tls"
      UPDATE_MARKER="# swirl-service updated: USE_TLS=true, USE_CERT=false"

      if ! grep -Fq "$UPDATE_MARKER" "$TEMPLATE_FILE"; then
        log "Update Marker not found; ensuring TLS + ACME configuration exists in ${TEMPLATE_FILE}"
        log "NOTE: nginx templates assume 'listen ...' and 'server_name ...' lines are adjacent for injection."

        tmp="$(mktemp)"
        awk -v update_marker="$UPDATE_MARKER" '
        {
          if ($0 ~ /\/\.well-known\/acme-challenge\//) acme_seen = 1

          # Inject TLS directives after server_name line following a 443 listen line
          if (prev ~ /listen[[:space:]]+443[[:space:]]+ssl;/ && $0 ~ /server_name[[:space:]].*;/) {
            print
            print ""
            print "      " update_marker
            print "      ssl_certificate /etc/letsencrypt/live/${SWIRL_FQDN}/fullchain.pem;"
            print "      ssl_certificate_key /etc/letsencrypt/live/${SWIRL_FQDN}/privkey.pem;"
            print "      include /etc/letsencrypt/options-ssl-nginx.conf;"
            print "      ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;"
            prev = $0
            next
          }

          # Ensure ACME challenge location exists in port-80 server block
          if (!acme_injected && !acme_seen &&
              prev ~ /listen[[:space:]]+80;/ &&
              $0 ~ /server_name[[:space:]].*;/) {

            print
            print ""
            print "      # swirl-service updated: add ACME webroot location"
            print "      location ^~ /.well-known/acme-challenge/ {"
            print "          root /var/www/certbot;"
            print "          default_type \"text/plain\";"
            print "          try_files $uri =404;"
            print "      }"
            acme_injected = 1
            prev = $0
            next
          }

          print
          prev = $0
        }
        ' "$TEMPLATE_FILE" > "$tmp" && mv "$tmp" "$TEMPLATE_FILE"
      fi

      CERT_LIVE_DIR="$PARENT_DIR/certbot/conf/live/$SWIRL_FQDN"
      if [ -f "$CERT_LIVE_DIR/fullchain.pem" ] && [ -f "$CERT_LIVE_DIR/privkey.pem" ]; then
        log "Cert files found; using TLS Nginx template."
        cp "$PARENT_DIR/nginx/nginx-template.tls" "$PARENT_DIR/nginx/nginx.template"
      else
        log "Cert files not found yet; using bootstrap HTTP Nginx template."
        cp "$PARENT_DIR/nginx/nginx-template.bootstrap" "$PARENT_DIR/nginx/nginx.template"
      fi

    else
      # USE_CERT == true
      log "TLS enabled with owned certificate. Selecting Nginx template (no certbot)."

      CERT_PATH="$PARENT_DIR/nginx/certificates/ssl/${SWIRL_FQDN}"
      if [ -f "$CERT_PATH/ssl_certificate.crt" ] && [ -f "$CERT_PATH/ssl_certificate_key.key" ]; then
        log "Found owned certificate and key in '${CERT_PATH}'"

        TEMPLATE_FILE="$PARENT_DIR/nginx/nginx-template.tls"
        UPDATE_MARKER="# swirl-service updated: USE_TLS=true, USE_CERT=true"

        if ! grep -Fq "$UPDATE_MARKER" "$TEMPLATE_FILE"; then
          log "Update Marker not found; updating Nginx template with owned certificate paths."
          tmp="$(mktemp)"
          awk -v update_marker="$UPDATE_MARKER" '
          {
            if (prev ~ /listen[[:space:]]+443[[:space:]]+ssl;/ && $0 ~ /server_name[[:space:]].*;/) {
              print
              print ""
              print "      " update_marker
              print "      ssl_certificate /etc/nginx/ssl/${SWIRL_FQDN}/ssl_certificate.crt;"
              print "      ssl_certificate_key /etc/nginx/ssl/${SWIRL_FQDN}/ssl_certificate_key.key;"
              prev = $0
              next
            }
            print
            prev = $0
          }
          ' "$TEMPLATE_FILE" > "$tmp" && mv "$tmp" "$TEMPLATE_FILE"
        else
          log "Nginx template already contains the owned certificate paths."
        fi

        cp "$PARENT_DIR/nginx/nginx-template.tls" "$PARENT_DIR/nginx/nginx.template"
      else
        error "Certificate or key not found in '${CERT_PATH}'."
        # Proceeding would start nginx with missing TLS assets; fail fast.
        exit 1
      fi
    fi

  else
    log "TLS is disabled. Using non-TLS Nginx template."
    cp "$PARENT_DIR/nginx/nginx-template.notls" "$PARENT_DIR/nginx/nginx.template"
  fi
else
  log "USE_NGINX is false. Nginx will not be started; using non-TLS template for consistency."
  cp "$PARENT_DIR/nginx/nginx-template.notls" "$PARENT_DIR/nginx/nginx.template"
fi

COMPOSE_PROFILES="$(get_active_profiles)"

# Final startup
log "Docker Compose Up with profiles: $COMPOSE_PROFILES"
# --remove-orphans: a container of a service this bundle no longer defines
# (swirl_nginx_reloader, which had the Docker socket) is removed, not left running.
COMPOSE_PROFILES="$COMPOSE_PROFILES" "${DOCKER_BIN}" compose -f "$COMPOSE_FILE" up --pull never --remove-orphans
