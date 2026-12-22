#!/bin/bash
set -e  # Exit the script immediately if any command fails

echo "Setting up SWIRL"

# auto populating Variables
export PROTOCOL=${PROTOCOL:-http}
if [ -z "$PORT" ]; then
  export CSRF_TRUSTED_ORIGINS=${CSRF_TRUSTED_ORIGINS:-$PROTOCOL://$SWIRL_FQDN}
else
  export CSRF_TRUSTED_ORIGINS=${CSRF_TRUSTED_ORIGINS:-$PROTOCOL://$SWIRL_FQDN:$PORT}
fi

# if $SWIRL_FQDN is not in ALLOWED_HOSTS, add it
if [[ -z "$ALLOWED_HOSTS" ]]; then
  export ALLOWED_HOSTS=localhost,$SWIRL_FQDN
elif [[ ! "$ALLOWED_HOSTS" =~ (^|,)$SWIRL_FQDN(,|$) ]]; then
  export ALLOWED_HOSTS=$ALLOWED_HOSTS,$SWIRL_FQDN
fi

echo "SWIRL_FQDN is set to: $SWIRL_FQDN"
echo "ALLOWED_HOSTS is set to: $ALLOWED_HOSTS"
echo "CSRF_TRUSTED_ORIGINS is set to: $CSRF_TRUSTED_ORIGINS"



# Remove any existing SWIRL configuration directory
rm -rf .swirl

# Collect Django static files and clear any previous ones
python manage.py collectstatic --noinput --clear

# Set Elasticsearch version, default to 8 if not provided
es_version=${SWIRL_ES_VERSION:-8}
if [ "$es_version" -eq 7 ]; then
  echo "Installing ES version 7"
  # If version is 7, uninstall default ES client and install specific compatible version
  pip uninstall elasticsearch --yes
  pip install elasticsearch==7.17.12
fi

echo "msal and oauth config loading"

# Create the API config directory if it doesn't exist
CONFIG_DIR="/app/static/api/config"
mkdir -p "$CONFIG_DIR"

python swirl.py config_default_api_settings

echo "msal and oauth config loading completed"

# Search-only mode (SWIRL_SEARCH_ONLY in .env): keep the local Ollama AI Provider
# rows inactive. Does nothing when the mode is off. A SWIRL version that predates
# the command only prints the warning; the start-up goes on.
if ! python manage.py search_only_sync; then
  echo "WARNING: search_only_sync did not run; AI Provider rows were not synced to SWIRL_SEARCH_ONLY" >&2
fi

# Wait for other services to initialize (e.g., database, search engines)
sleep 30

# Initialize the Semantic Cache backends (idempotent): the swirl_corpus /
# swirl_memory Qdrant collections and the S3 document-storage bucket.
# Warn loudly on failure but keep starting - search works without the cache.
if ! python manage.py init_qdrant; then
  echo "WARNING: init_qdrant failed - Semantic Cache collections not initialized; cache queries will be unavailable" >&2
fi
if ! python manage.py init_storage; then
  echo "WARNING: init_storage failed - cache document storage bucket not initialized" >&2
fi

# Start background workers and the Daphne web server.
# "celery-worker" stands for the search, page-fetch, interactive and maintenance
# workers (and the search orchestrator when it is configured). It does not
# include the corpus worker, which indexes documents for the Semantic Cache, so
# that one is named here. Without it, documents sent to the cache wait in the
# queue and are never indexed.
echo "Starting SWIRL"
python swirl.py start celery-worker celery-corpus-worker celery-healthcheck-worker celery-beats
exec daphne -b 0.0.0.0 -p ${SWIRL_PORT:-8000} swirl_server.asgi:application >> /app/logs/django.log 2>&1
