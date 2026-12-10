#!/bin/bash
####
# Main installation script for SWIRL application. Sets up environment, installs dependencies, and configures services.
####

set -e

PROG=`basename "$0"`

# Logging function
function log() {
    echo "[$(date +%Y-%m-%dT%H:%M:%S) ${PROG}] $1"
}

# Error logging function
function error() {
    echo "[$(date +%Y-%m-%dT%H:%M:%S) ${PROG} ERROR] $1"
}

# Find full path to Docker binary
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export DOCKER_BIN="$(command -v docker)"

log "This script will require Sudo at several points you will be prompted for admin creds."

if [[ "$OSTYPE" == "linux-gnu"* ]]; then

    ## Che for minimum disk space
    MIN_FREE_GB=60
    avail_kb=$(df --output=avail / | tail -n 1)
    avail_gb=$((avail_kb / 1024 / 1024))

    if [ "$avail_gb" -lt "$MIN_FREE_GB" ]; then
        error "Not enough free disk space on /. At least ${MIN_FREE_GB}GB free is required, but only ${avail_gb}GB is available."
        error "Consider resizing the VM disk or attaching a larger data disk and configuring containerd to use it."
        exit 1
    fi

    # Setup Official Docker Repository for later installs
    sudo apt-get install -y ca-certificates curl
    install -m 0755 -d /etc/apt/keyrings
    sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    sudo  chmod a+r /etc/apt/keyrings/docker.asc
    echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu \
    $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
    sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

    sudo apt-get update

    # Install required packages
    sudo apt-get install -y \
    apt-transport-https \
    software-properties-common \
    docker-ce \
    docker-ce-cli \
    containerd.io \
    docker-buildx-plugin\
    docker-compose-plugin \
    certbot \
    docker-compose

    # Ensure all patches and security fixes updated
    sudo apt-get install -y
fi

# Get our location in the file system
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
        # .env holds the license, passwords, SECRET_KEY and tokens: its owner only.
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
        error ".env.example file not found. Cannot create .env file."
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

# Load environment variables from .env
log "Loading env file $ENV_FILE and sourcing shared functions..."
source "$ENV_FILE"
source "$PARENT_DIR/scripts/swirl-shared.sh"

# Sanity checks for required env vars
if [ -z "$SWIRL_VERSION" ] || [ -z "$SWIRL_PATH" ]; then
    error "SWIRL_VERSION and SWIRL_PATH must all be set in .env file."
    exit 1
fi


if [ "$USE_TLS" == "true" ]; then
    if [ "$USE_CERT" == "false" ]; then
        OPTIONS_FILE="$PARENT_DIR/certbot/conf/options-ssl-nginx.conf"
        DHPARAMS_FILE="$PARENT_DIR/certbot/conf/ssl-dhparams.pem"

        # Fetch certbot configuration files if necessary
        if [ -f "$OPTIONS_FILE" ] && [ -f "$DHPARAMS_FILE" ]; then
            log "Certbot configuration files already exist."
        else
            log "Fetching Certbot configuration files..."
            if [ ! $(which curl) ]; then
                error "curl is not installed. Please install curl to fetch Certbot configuration files or Install them manually (see 'TLS Configuration with Let's Encrypt & Certbot (optional)' section of Readme)"
            fi
            sudo  mkdir -p "$PARENT_DIR/certbot/conf"
            # -f: a moved file must fail here, not be saved as an error page that Nginx then reads.
            sudo curl -fsSL -o "$PARENT_DIR/certbot/conf/options-ssl-nginx.conf" https://raw.githubusercontent.com/certbot/certbot/main/certbot/src/certbot/_internal/plugins/nginx/tls_configs/options-ssl-nginx.conf \
                || error "Could not fetch options-ssl-nginx.conf for Certbot. See doc/service-setup.md to add it by hand."
            sudo curl -fsSL -o "$PARENT_DIR/certbot/conf/ssl-dhparams.pem" https://raw.githubusercontent.com/certbot/certbot/main/certbot/src/certbot/ssl-dhparams.pem \
                || error "Could not fetch ssl-dhparams.pem for Certbot. See doc/service-setup.md to add it by hand."
        fi
    fi
fi

if [[ "$OSTYPE" == "darwin"* ]]; then
    log "Running on macOS (user-level LaunchAgent)."

    SERVICE_FILE="$PARENT_DIR/scripts/com.swirl.service.plist"
    REPLACEMENT="$PARENT_DIR/scripts/swirl-service.sh"

    log "Patching service .plist file to use $REPLACEMENT..."
    sudo sed -i '' "s|{{SWIRL_SCRIPT_PATH}}|$REPLACEMENT|g" "$SERVICE_FILE"
    sudo sed -i '' "s|{{HOME_LOG_PATH}}|$HOME|g" "$SERVICE_FILE"
    log "Service .plist file successfully patched"

    log "Copying service .plist file to ~/Library/LaunchAgents/"
    sudo cp "$SERVICE_FILE" ~/Library/LaunchAgents/com.swirl.service.plist
    log "Service .plist file successfully copied to ~/Library/LaunchAgents/com.swirl.service.plist"

    # Verifies if the current shell is a valid GUI session
    if launchctl print "gui/$(id -u)" &>/dev/null; then
        log "Session supports user-level LaunchAgent. Bootstrapping..."

        sudo launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.swirl.service.plist 2>/dev/null || true
        sudo launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.swirl.service.plist
        sudo launchctl enable gui/$(id -u)/com.swirl.service

        log "LaunchAgent bootstrapped successfully."
        log "Login to docker with sudo scripts/docker-login.sh"
        log "Install docker images with sudo scripts/install-docker-images.sh and you can start and monitor the service."
        log "To start SWIRL manually, run the following command in a terminal: 'launchctl kickstart -k gui/\$(id -u)/com.swirl.service'"
    else
        log "Current shell is not a GUI session."
        log "You must manually run the following command in a terminal: 'launchctl bootstrap gui/\$(id -u) ~/Library/LaunchAgents/com.swirl.service.plist'"
    fi
elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
    log "Running on Linux."


    if [ ! -f "/etc/logrotate.d/swirl" ]; then
      sudo cp  $PARENT_DIR/scripts/logrotate.d-swirl /etc/logrotate.d/swirl
    fi

    if [ ! -f "/etc/systemd/system/swirl.service" ]; then
        log "Copying swirl.service to /etc/systemd/system/"
        TEMPLATE_FILE="$PARENT_DIR/scripts/swirl.service.template"
        TARGET_FILE="/etc/systemd/system/swirl.service"

        if [ -f "$TEMPLATE_FILE" ]; then
            sudo bash -c "sed -e \"s|{{WORKING_DIRECTORY}}|$PARENT_DIR|g\" \"$TEMPLATE_FILE\" > \"$TARGET_FILE\""
            log "swirl.service generated and copied to /etc/systemd/system/"
        else
            error "swirl.service.template not found in $PARENT_DIR/scripts/."
        fi
        sudo systemctl daemon-reload
    else
        log "swirl.service already exists in /etc/systemd/system/"
    fi
    sudo systemctl enable swirl

    log "Login to docker with sudo scripts/docker-login.sh"
    log "Install docker images with sudo scripts/install-docker-images.sh and you can start and monitor the service."
    log "Start Service via: systemctl start swirl"
    log "Monitor Service via: journalctl -u swirl"

else
    error "Unsupported OS: $OSTYPE"
fi
# prevent setup on subsequent runs
#touch "$SERVICE_SETUP_FLAG"
log "Host setup complete"
exit 0
