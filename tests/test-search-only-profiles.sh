#!/bin/bash
#
# Tests for search-only mode in the compose bundle. No containers are started and
# no secrets are needed.
#
#   1. scripts/swirl-shared.sh: search_only_enabled and get_active_profiles pick
#      the right profiles for every value of SWIRL_SEARCH_ONLY and every licence.
#   2. docker-compose.yml: `docker compose config` is valid in both modes, the
#      full stack still contains ollama, search-only does not, and swirl no longer
#      depends on a service that is not there.
#
# Run from anywhere:  bash tests/test-search-only-profiles.sh
#
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAILS=0
CHECKS=0

pass() { CHECKS=$((CHECKS + 1)); echo "ok   - $1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILS=$((FAILS + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && echo "       $2"; }

expect_eq() { # description expected actual
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi
}

# ---------------------------------------------------------------------------
# 1. The profile functions
# ---------------------------------------------------------------------------

# profiles_for <SWIRL_SEARCH_ONLY> <SWIRL_LICENSE>  (setup profile off, no nginx/db/mcp)
profiles_for() {
    (
        unset USE_LOCAL_POSTGRES USE_NGINX USE_TLS USE_CERT MCP_ENABLED
        export SWIRL_SEARCH_ONLY="$1" SWIRL_LICENSE="$2" INCLUDE_SETUP_PROFILE=false
        # shellcheck disable=SC1091
        source "$ROOT/scripts/swirl-shared.sh"
        get_active_profiles 2>/dev/null
    )
}

CHAT='{"owner": "x", "max_users": 5, "expiration": "2099-01-01", "chat_api": "True", "key": "00"}'
CHAT_BOOL='{"owner": "x", "max_users": 5, "expiration": "2099-01-01", "chat_api": true, "key": "00"}'
CACHE='{"owner": "x", "max_users": 5, "expiration": "2099-01-01", "cache": true, "key": "00"}'
CHAT_FALSE='{"owner": "x", "max_users": 5, "expiration": "2099-01-01", "chat_api": "False", "key": "00"}'
SEARCH='{"owner": "x", "max_users": 5, "expiration": "2099-01-01", "key": "00"}'
CACHE_EXPIRY_ONLY='{"owner": "x", "max_users": 5, "expiration": "2099-01-01", "cache_expiration": "2099-01-01", "key": "00"}'

# The default for an existing install: variable absent or empty, full stack.
expect_eq "unset keeps the full stack (existing installs do not change)"  "svc" "$(profiles_for '' "$SEARCH")"
expect_eq "unset with no licence keeps the full stack"                     "svc" "$(profiles_for '' '')"

# Explicit values win over the licence.
expect_eq "True turns it on with a search-only licence"                    "search-only" "$(profiles_for True "$SEARCH")"
expect_eq "True turns it on even with a chat licence"                      "search-only" "$(profiles_for True "$CHAT")"
expect_eq "true (lowercase) turns it on"                                   "search-only" "$(profiles_for true "$CHAT")"
expect_eq "1 turns it on"                                                  "search-only" "$(profiles_for 1 "$CHAT")"
expect_eq "quoted \"True\" turns it on"                                    "search-only" "$(profiles_for '"True"' "$CHAT")"
expect_eq "False keeps the full stack with a search-only licence"          "svc" "$(profiles_for False "$SEARCH")"
expect_eq "False keeps the full stack with a cache licence"                "svc" "$(profiles_for False "$CACHE")"
expect_eq "0 keeps the full stack"                                         "svc" "$(profiles_for 0 "$SEARCH")"

# auto: derived from the licence.
expect_eq "auto + licence without chat_api or cache is search-only"        "search-only" "$(profiles_for auto "$SEARCH")"
expect_eq "auto + chat_api True keeps the full stack"                      "svc" "$(profiles_for auto "$CHAT")"
expect_eq "auto + chat_api true (boolean) keeps the full stack"            "svc" "$(profiles_for auto "$CHAT_BOOL")"
expect_eq "auto + chat_api False is search-only"                           "search-only" "$(profiles_for auto "$CHAT_FALSE")"
expect_eq "auto + cache true keeps the full stack"                         "svc" "$(profiles_for auto "$CACHE")"
expect_eq "auto + only cache_expiration is search-only"                    "search-only" "$(profiles_for auto "$CACHE_EXPIRY_ONLY")"
expect_eq "auto + AUTO (case) works"                                       "search-only" "$(profiles_for AUTO "$SEARCH")"
expect_eq "auto + no licence text keeps the full stack"                    "svc" "$(profiles_for auto '')"

# Anything else is off.
expect_eq "an unrecognised value is off"                                   "svc" "$(profiles_for maybe "$SEARCH")"

# The other profile switches still compose with the mode.
combined="$(
    unset USE_LOCAL_POSTGRES USE_NGINX USE_TLS USE_CERT MCP_ENABLED
    export SWIRL_SEARCH_ONLY=True SWIRL_LICENSE="$SEARCH" INCLUDE_SETUP_PROFILE=false
    export USE_LOCAL_POSTGRES=true USE_NGINX=true MCP_ENABLED=true
    # shellcheck disable=SC1091
    source "$ROOT/scripts/swirl-shared.sh"
    get_active_profiles 2>/dev/null
)"
expect_eq "db, nginx and mcp are added after search-only"                  "search-only,db,nginx,mcp" "$combined"

# ---------------------------------------------------------------------------
# 2. docker compose config
# ---------------------------------------------------------------------------

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
    echo "skip - docker compose is not available; skipping the compose config checks"
else
    # The swirl services read env_file: .env, which must exist for `config`.
    CREATED_ENV=false
    if [ ! -f "$ROOT/.env" ]; then
        cp "$ROOT/env.example" "$ROOT/.env"
        CREATED_ENV=true
    fi
    cleanup() { [ "$CREATED_ENV" = true ] && rm -f "$ROOT/.env"; }
    trap cleanup EXIT

    export SWIRL_VERSION="${SWIRL_VERSION:-v0_0_0}" TIKA_VERSION="${TIKA_VERSION:-v0_0_0}"
    compose() { (cd "$ROOT" && docker compose "$@"); }

    full_services="$(COMPOSE_PROFILES='svc,db,setup' compose config --services 2>&1 | sort | tr '\n' ' ')"
    so_services="$(COMPOSE_PROFILES='search-only,db,setup' compose config --services 2>&1 | sort | tr '\n' ' ')"

    case " $full_services " in *" ollama "*) pass "svc profile still starts ollama (existing installs do not change)" ;;
        *) fail "svc profile still starts ollama" "$full_services" ;; esac
    case " $so_services " in *" ollama "*) fail "search-only starts no ollama" "$so_services" ;;
        *) pass "search-only starts no ollama" ;; esac
    for svc in swirl swirl-init swirl-job postgres redis-broker redis-cache qdrant seaweedfs tika; do
        case " $so_services " in *" $svc "*) pass "search-only still starts $svc" ;;
            *) fail "search-only still starts $svc" "$so_services" ;; esac
    done

    if COMPOSE_PROFILES='svc,db,setup' compose config --quiet >/dev/null 2>&1; then
        pass "docker compose config is valid for the full stack"
    else
        fail "docker compose config is valid for the full stack" "$(COMPOSE_PROFILES='svc,db,setup' compose config --quiet 2>&1 | head -3)"
    fi
    if COMPOSE_PROFILES='search-only,db,setup' compose config --quiet >/dev/null 2>&1; then
        pass "docker compose config is valid for search-only"
    else
        fail "docker compose config is valid for search-only" "$(COMPOSE_PROFILES='search-only,db,setup' compose config --quiet 2>&1 | head -3)"
    fi

    # swirl's dependency on ollama is optional (required: false), so it is not an
    # error when the service is not in the active profiles. Where ollama is active,
    # swirl still waits for it to start.
    ollama_dep() { # profiles -> "condition required" of swirl's depends_on.ollama
        COMPOSE_PROFILES="$1" compose config 2>/dev/null | awk '
            /^  swirl:/ {f=1; next}
            f && /^  [a-z]/ {f=0}
            f && /^    depends_on:/ {d=1; next}
            d && /^    [a-z]/ {d=0}
            d && /^      ollama:/ {o=1; next}
            d && o && /^      [a-z]/ {o=0}
            o && /condition:/ {c=$2}
            o && /required:/ {r=$2}
            END {print c, r}'
    }
    expect_eq "swirl waits for ollama to start, optionally (full stack)" "service_started false" "$(ollama_dep 'svc,db,setup')"
    expect_eq "swirl's ollama dependency is optional in search-only"     "service_started false" "$(ollama_dep 'search-only,db,setup')"
fi

echo
echo "$((CHECKS - FAILS)) of $CHECKS checks passed"
[ "$FAILS" -eq 0 ]
