#!/bin/bash
####
# Shared functions and variables for SWIRL scripts. Include after sourcing .env file.
####
set -e

# Search-only mode: SWIRL runs without the Ollama language model container.
# Returns 0 (true) when the mode is on, 1 otherwise. Reads SWIRL_SEARCH_ONLY:
#   true / 1 / yes / on   on
#   false / 0 / no / off  off
#   auto                  on when SWIRL_LICENSE carries neither chat_api nor cache
#   unset, empty, other   off, so an existing install keeps its current stack
# An explicit true or false always wins over the licence. The application reads
# the same variable with the same rules (swirl/search_only.py), so the stack and
# the app agree. The licence signature is checked by the application, not here.
search_only_enabled() {
    local setting
    setting="$(printf '%s' "${SWIRL_SEARCH_ONLY:-}" | tr -d "\"' " | tr '[:upper:]' '[:lower:]')"
    case "$setting" in
        true|1|yes|on)
            return 0
            ;;
        false|0|no|off|"")
            return 1
            ;;
        auto)
            # No licence text means nothing to derive from: keep the full stack.
            if [ -z "${SWIRL_LICENSE:-}" ]; then
                return 1
            fi
            if printf '%s' "$SWIRL_LICENSE" | grep -Eiq '"(chat_api|cache)"[[:space:]]*:[[:space:]]*"?true"?'; then
                return 1
            fi
            return 0
            ;;
        *)
            echo "[WARN] SWIRL_SEARCH_ONLY='${SWIRL_SEARCH_ONLY}' is not true, false or auto; treating it as false." >&2
            return 1
            ;;
    esac
}

# Function to determine active Docker Compose profiles based on environment variables
get_active_profiles() {
    local profiles="svc"

    # Search-only mode swaps the svc profile for search-only: the same services
    # without the ollama container (see docker-compose.yml).
    if search_only_enabled; then
        profiles="search-only"
    fi

    if [ "${USE_LOCAL_POSTGRES:-false}" = "true" ]; then
        profiles="$profiles,db"
    fi

    if [ "${USE_NGINX:-false}" = "true" ]; then
        profiles="$profiles,nginx"

        # Add Certbot profile if using TLS without owned certificate
        if [ "${USE_TLS:-false}" = "true" ] && [ "${USE_CERT:-false}" = "false" ]; then
            profiles="$profiles,certbot"
        fi
    fi

    if [ "${MCP_ENABLED:-false}" = "true" ]; then
        profiles="$profiles,mcp"
    fi

    # Add setup profile if one-time job hasn't been completed.
    # Default: include it (runtime scripts want it). Install scripts can disable.
    if [ "${INCLUDE_SETUP_PROFILE:-true}" = "true" ]; then
        if [ -z "${PARENT_DIR:-}" ]; then
            echo "[ERROR] PARENT_DIR is not set; cannot locate one-time setup flag." >&2
            exit 1
        fi

        local onetime_job_flag="$PARENT_DIR/.swirl-application-setup-job-complete.flag"
        if [ ! -f "$onetime_job_flag" ]; then
            profiles="$profiles,setup"
        fi
    fi

    echo "$profiles"
}
