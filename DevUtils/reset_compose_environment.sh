#!/usr/bin/env bash
#
# Resets this SWIRL Docker Compose environment: stops the stack and removes
# SWIRL's containers, network and data volumes (database, Qdrant, SeaweedFS).
#
# It removes what this bundle's docker-compose.yml defines and nothing else:
# other containers, images and volumes on this machine are left alone.
#
# Usage: DevUtils/reset_compose_environment.sh [--yes]
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
COMPOSE_FILE="$PARENT_DIR/docker-compose.yml"

# docker-compose.yml reads .env; without it docker compose stops with an error.
if [ ! -f "$PARENT_DIR/.env" ]; then
  echo "No .env in $PARENT_DIR: this does not look like an installed SWIRL environment. Nothing was changed."
  exit 1
fi

if [ "${1:-}" != "--yes" ]; then
  echo "This deletes SWIRL's database and cache data in $PARENT_DIR:"
  echo "  volumes swirl_db_data, swirl_qdrant_data, swirl_seaweed_data, and SWIRL's containers and network."
  printf "Type 'reset' to continue: "
  read -r answer
  if [ "$answer" != "reset" ]; then
    echo "Nothing was changed."
    exit 1
  fi
fi

# Stop SWIRL
if [[ "$OSTYPE" == "linux-gnu"* ]] && command -v systemctl >/dev/null 2>&1; then
  systemctl stop swirl || true
fi

# Remove SWIRL's containers, network and the volumes docker-compose.yml names
docker compose -f "$COMPOSE_FILE" --profile all down --volumes --remove-orphans

# Set-up runs again on the next start
rm -f "$PARENT_DIR"/.swirl-*.flag "$PARENT_DIR"/.swirl-flags/*.flag || true

# Show what is left with 'swirl' in its name
docker volume ls --filter "name=swirl"
docker ps -a --filter "name=swirl"
