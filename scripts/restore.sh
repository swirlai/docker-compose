#!/usr/bin/env bash
set -e

# The unpacked backup holds .env, certificate keys and the database dump:
# nobody but the user running the restore may read it.
umask 077

# Global variables
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SCRIPT_DIR
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
PARENT_DIR_NAME="$(basename "$PARENT_DIR")"
export PARENT_DIR PARENT_DIR_NAME

# A new directory with a name nobody can predict, readable by this user only.
WORKING_DIR="$(mktemp -d /tmp/swirl-restore.XXXXXXXX)"
export WORKING_DIR
# Whatever way the script ends, the unencrypted working copy does not stay behind.
trap 'rm -rf "$WORKING_DIR"' EXIT

# ----------------------
# Functions
# ----------------------

function info() {
    echo "[$(date +%Y-%m-%dT%H:%M:%S) INFO] $1"
}

function error() {
    echo "[$(date +%Y-%m-%dT%H:%M:%S) ERROR] $1"
    exit 1
}

# Clean up on errors
cleanup() {
    # Leave the working directory before removing it.
    cd "$PARENT_DIR"
    rm -rf $WORKING_DIR
    if [ -d $WORKING_DIR ]; then
        error "Failed to clean up working directory $WORKING_DIR"
    else
        info "Cleaned up working directory $WORKING_DIR"
    fi
}

restore_db() {
    # start postgres
    if [ "$USE_LOCAL_POSTGRES" == "true" ]; then
        info "Starting local Postgres."
        pushd $PARENT_DIR
        COMPOSE_PROFILES=db docker compose up --pull never -d
        popd
        info "Started local Postgres."
        sleep 15
    fi

  # Database connection, as the bundle's own postgres service reads it from
  # .env (docker-compose.yml). The client must be at least as new as the
  # server that wrote the dump.
  PG_CLIENT_IMAGE="postgres:${POSTGRES_VERSION:-16}"
  PG_HOST="${SQL_HOST:-postgres}"
  PG_PORT="${SQL_PORT:-5432}"
  PG_USER="${SQL_USER:-postgres}"
  PG_DATABASE="${SQL_DATABASE:-swirl}"

  # Locate the latest SQL dump file (named after the database it came from)
  DUMPFILE=$(ls -rt $WORKING_DIR/sql/*.sql|tail -n 1)
  if [ -z "$DUMPFILE" ]; then
    find $WORKING_DIR/sql
    error "No SQL dump file found in $WORKING_DIR/sql"
  fi

  # Check if the database has user tables
  # -e PGPASSWORD without a value hands the variable over from this shell,
  # so the password is not on a command line that `ps` shows.
  TABLE_COUNT=$(PGPASSWORD="$SQL_PASSWORD" docker run --rm \
    --network=swirl_network \
    -e PGPASSWORD \
    "$PG_CLIENT_IMAGE" \
    psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DATABASE" -t -c "SELECT count(*) FROM pg_tables WHERE schemaname='public';" | xargs)

  if [ "$TABLE_COUNT" -gt 0 ]; then
    CLEAN_FLAG="--clean"
    info "Database is not empty, using --clean for pg_restore"
  else
    CLEAN_FLAG=""
    info "Database is empty, not using --clean for pg_restore"
  fi

  info "Restoring database from $DUMPFILE"

  PGPASSWORD="$SQL_PASSWORD" docker run --rm \
    --network=swirl_network \
    -e PGPASSWORD \
    -e WORKING_DIR=$WORKING_DIR \
    -e DUMPFILE=$DUMPFILE \
    -v $WORKING_DIR:/$WORKING_DIR \
    "$PG_CLIENT_IMAGE" \
    pg_restore $CLEAN_FLAG -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DATABASE" -c $DUMPFILE
}

function check_environment() {
  # does swirl_postgres container exist?
  if ! docker ps -a --format '{{.Names}}' | grep -q swirl_postgres; then
    error "swirl_postgres container does not exist. Please start the swirl services first."
  fi

  # does swirl_app container exist?
  if ! docker ps -a --format '{{.Names}}' | grep -q swirl_app; then
    error "swirl_app container does not exist. Please start the swirl services first."
  fi
 }

function unpack_archive() {
  : ${ENCRYPTION_PASSWORD:="$ADMIN_PASSWORD"}


  mkdir -p $WORKING_DIR
  info "Decrypting backup file $BACKUP_FILE in $WORKING_DIR"
  # The passphrase goes to gpg on its input, as backup.sh does, not on a
  # command line that `ps` shows.
  printf '%s\n' "$ENCRYPTION_PASSWORD" | gpg --batch --yes \
    --passphrase-fd 0 \
    --output $WORKING_DIR/backup.tar.gz --decrypt $BACKUP_FILE
  pushd $WORKING_DIR
  tar xvfz $WORKING_DIR/backup.tar.gz
}

# backup.sh stores the SWIRL directory under its full path. Files go back into
# this SWIRL directory and nowhere else: the restore runs as root, and an
# archive must not be able to write to the rest of the machine.
function check_file_tree() {
  FILES_SRC="${WORKING_DIR}${PARENT_DIR}"
  if [ "${RESTORE_TO_ORIGINAL_PATHS:-false}" = "true" ]; then
    info "RESTORE_TO_ORIGINAL_PATHS=true: files go back to the paths recorded in the backup, wherever they are."
    return 0
  fi
  if [ ! -d "$FILES_SRC" ]; then
    error "This backup does not hold the directory $PARENT_DIR, so it was taken from a SWIRL directory at another path. Nothing was restored. Run restore.sh from a SWIRL directory at the original path, or set RESTORE_TO_ORIGINAL_PATHS=true to write the files back to the paths recorded in the backup."
  fi
}
# ----------------------
# Main
# ----------------------

# variables from env
# variables from env
ENV_FILE="${PARENT_DIR}/.env"
export ENV_FILE

if [ ! -f $ENV_FILE ]; then
    error "Environment file $ENV_FILE not found. Exiting."
fi
source $ENV_FILE

export BACKUP_FILE=$1
if [ ! -f "$BACKUP_FILE" ]; then
    info "Usage: $0 <backup_file>"
    error "Backup file $BACKUP_FILE not found. Exiting."
fi


# print environment variables
info "Environment variables:"
info "  ENV_FILE: $ENV_FILE"
info "  WORKING_DIR: $WORKING_DIR"


trap 'cleanup' ERR
# stop SWIRL to get a consistent backup
# and to prevent auto restart of containers
systemctl stop swirl
check_environment
unpack_archive
check_file_tree
restore_db


info "Restoring application files from $WORKING_DIR"
# Clear all but the files for restoration
rm -rf $WORKING_DIR/sql
rm -f $WORKING_DIR/backup.tar.gz

# Restore files
if [ "${RESTORE_TO_ORIGINAL_PATHS:-false}" = "true" ]; then
  rsync -rvlHtogpc $WORKING_DIR/ /
else
  rsync -rvlHtogpc "$FILES_SRC/" "$PARENT_DIR/"
fi

info "Restore complete"
cleanup
