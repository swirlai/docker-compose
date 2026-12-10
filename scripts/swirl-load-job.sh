#!/bin/bash
set -e  # Exit the script if any command fails

# Helper function to update fields in the config JSON using jq.
# A value from .env is handed to jq as data (--arg name value, then $name in
# the filter), never pasted into the filter: a quote or a backslash in a
# secret would otherwise break the filter or change what it does.
function update_json() {
  local input_file=$1
  local jq_filter=$2
  shift 2
  local tmp_file
  tmp_file=$(mktemp)

  jq "$@" "$jq_filter" "$input_file" > "$tmp_file" && mv "$tmp_file" "$input_file"
}

# Create a Django superuser using environment variables for email and password
DJANGO_SUPERUSER_PASSWORD=$ADMIN_PASSWORD python manage.py createsuperuser --email $ADMIN_USER_EMAIL --username admin --noinput;

# Check if MSAL configuration is present
if [ -n "$MSAL_AUTH_REDIRECT_URI" ]; then
  echo "MSAL configuration detected, M365 Search Providers will be enabled"

  # Enable Microsoft 365 search providers in the preloaded configuration
  PROVIDERS_FILE="/app/SearchProviders/preloaded.json"
  update_json "$PROVIDERS_FILE" 'map(if .name == "Outlook Messages - Microsoft 365" then .active = true else . end)'
  update_json "$PROVIDERS_FILE" 'map(if .name == "Calendar Events - Microsoft 365" then .active = true else . end)'
  update_json "$PROVIDERS_FILE" 'map(if .name == "OneDrive Files - Microsoft 365" then .active = true else . end)'
  update_json "$PROVIDERS_FILE" 'map(if .name == "SharePoint Sites - Microsoft 365" then .active = true else . end)'
  update_json "$PROVIDERS_FILE" 'map(if .name == "Teams Chat - Microsoft 365" then .active = true else . end)'

  # If the Microsoft client secret is provided, enable MSAL authentication
  if [ -n "$MICROSOFT_CLIENT_SECRET" ]; then
    echo "Microsoft client secret found — enabling MSAL authentication"

    AUTH_TARGET="/app/swirl/fixtures/DefaultAuthenticators.json"

    # Update authenticator config with values from environment variables
    update_json "$AUTH_TARGET" '.[0].fields.active = true'
    update_json "$AUTH_TARGET" '.[0].fields.client_id = $v' --arg v "$MS_AUTH_CLIENT_ID"
    update_json "$AUTH_TARGET" '.[0].fields.client_secret = $v' --arg v "$MICROSOFT_CLIENT_SECRET"
    update_json "$AUTH_TARGET" '.[0].fields.app_uri = "https://" + $v' --arg v "$SWIRL_FQDN"
    update_json "$AUTH_TARGET" '.[0].fields.auth_uri = $v' --arg v "$MSAL_AUTH_AUTHORITY"
    update_json "$AUTH_TARGET" '.[0].fields.token_uri = $v' --arg v "$OAUTH_CONFIG_TOKEN_ENDPOINT"
  else
    echo "No MICROSOFT_CLIENT_SECRET configuration detected, Microsoft authentication for search providers will not be enabled"
  fi

else
  echo "No MSAL configuration detected, M365 Search Providers will not be enabled"
fi

# If Azure Government compatibility is enabled, adjust provider URLs accordingly
if [ "$AZ_GOV_COMPATIBLE" == "true" ]; then
  echo "Processing Search Providers for Azure Government"
  PROVIDERS_FILE="/app/SearchProviders/preloaded.json"
  tmp_file=$(mktemp)

  # Replace microsoft.com with microsoft.us for all entries
  sed 's/microsoft\.com/microsoft.us/g' "$PROVIDERS_FILE" > "$tmp_file" && mv "$tmp_file" "$PROVIDERS_FILE"
fi

# Load SWIRL's initial data
python swirl.py load_data
python swirl.py reload_ai_prompts
python swirl.py load_branding

# Point the preloaded Ollama AI Providers at the ollama sidecar
python manage.py reconcile_ollama_url

# Optionally SWIRL API User if environment variables are set
if [ -n "$SWIRL_API_USERNAME" ] && [ -n "$SWIRL_API_PASSWORD" ]; then
  echo "MCP Support: Creating SWIRL API user: $SWIRL_API_USERNAME"
  # The name and password are read from the environment inside Python. They
  # are not pasted into the code, where a quote would break it, and they do
  # not appear on the command line.
  export SWIRL_API_USERNAME SWIRL_API_PASSWORD
  python manage.py shell -c "import os; from django.contrib.auth.models import User, Group; user=User.objects.create_user(username=os.environ['SWIRL_API_USERNAME'], password=os.environ['SWIRL_API_PASSWORD']); group, _ = Group.objects.get_or_create(name='swirl_auto_provisioned_group'); user.groups.add(group)"
fi

# Provision the API token the built-in MCP sidecar authenticates with. Every
# MCP request acts as this SWIRL user. The default is admin; SWIRL_MCP_USER
# names another account, for example the API user created just above.
if [ -n "$SWIRL_MCP_TOKEN" ]; then
  MCP_USER="${SWIRL_MCP_USER:-admin}"
  echo "MCP Support: provisioning the MCP sidecar's token for user: $MCP_USER"
  python manage.py ensure_token "$MCP_USER"
fi

# Mark one-time setup as complete (only reached if everything succeeded)
FLAG_PATH="/host-flags/swirl-application-setup-job-complete.flag"
echo "Setup complete; writing flag: $FLAG_PATH"
touch "$FLAG_PATH"
