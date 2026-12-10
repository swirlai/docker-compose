#!/usr/bin/env bash
set -e

# The working copy and the archive hold .env, certificate keys and the database
# dump: nobody but the user running the backup may read them.
umask 077

function info() {
    echo "[$(date +%Y-%m-%dT%H:%M:%S) INFO] $1"
}

function error() {
    echo "[$(date +%Y-%m-%dT%H:%M:%S) ERROR] $1"
    exit 1
}

# Global variables
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SCRIPT_DIR
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
PARENT_DIR_NAME="$(basename "$PARENT_DIR")"
export PARENT_DIR PARENT_DIR_NAME

BACKUP_DIR="${PARENT_DIR}/backups"
DATESTAMP=$(date +%Y-%b-%d-%H%M)
export BACKUP_DIR DATESTAMP

# variables from env
ENV_FILE="${PARENT_DIR}/.env"
export ENV_FILE

if [ ! -f $ENV_FILE ]; then
    error "Environment file $ENV_FILE not found. Exiting."
fi
source $ENV_FILE



# Database connection, as the bundle's own postgres service reads it from .env
# (docker-compose.yml). The dump file is named after the database.
PG_CLIENT_IMAGE="postgres:${POSTGRES_VERSION:-16}"
PG_HOST="${SQL_HOST:-postgres}"
PG_PORT="${SQL_PORT:-5432}"
PG_USER="${SQL_USER:-postgres}"
PG_DATABASE="${SQL_DATABASE:-swirl}"
SQL_DATABASE="$PG_DATABASE"

# A new directory with a name nobody can predict, readable by this user only.
WORKING_DIR="$(mktemp -d /tmp/swirl-backup.XXXXXXXX)"
export WORKING_DIR
# Whatever way the script ends, the unencrypted working copy does not stay behind.
trap 'rm -rf "$WORKING_DIR"' EXIT
# files for process
export SQL_DUMP_ENV_FILE=sql/$SQL_DATABASE-$DATESTAMP.sql
export TAR_FILE=swirl-backup-$DATESTAMP.tar.gz

# ----------------------
# Functions
# ----------------------

# Clean up on errors
function cleanup() {
    # Leave the working directory before removing it.
    cd "$PARENT_DIR"
    rm -rf $WORKING_DIR
    if [ -d $WORKING_DIR ]; then
        error "Failed to clean up working directory $WORKING_DIR"
    else
        info "Cleaned up working directory $WORKING_DIR"
    fi
}

function backup_db() {
    # start postgres
    if [ "$USE_LOCAL_POSTGRES" == "true" ]; then
        info "Starting local Postgres."
        pushd $PARENT_DIR
        COMPOSE_PROFILES=db docker compose up --pull never -d
        popd
        info "Started local Postgres."
        sleep 15
    fi

    info "Starting backup of $SQL_DATABASE to $SQL_DUMP_ENV_FILE"
    pushd $WORKING_DIR
    # The client must be at least as new as the server: pg_dump refuses a
    # server newer than itself. Use the image, user and database of this
    # deployment (.env), which is what the postgres container was started with.
    # -e PGPASSWORD without a value hands the variable over from this shell,
    # so the password is not on a command line that `ps` shows.
    PGPASSWORD="$SQL_PASSWORD" docker run --rm \
      --network=swirl_network \
      -e PGPASSWORD \
      "$PG_CLIENT_IMAGE" \
      pg_dump -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DATABASE" -F c > $SQL_DUMP_ENV_FILE
}

function backup_files() {
  info "Copying $PARENT_DIR directory to $WORKING_DIR"
  FILE_BACKUP_DIR=$WORKING_DIR/$(dirname "$PARENT_DIR")
  mkdir -p $FILE_BACKUP_DIR
  rsync -rvlHtogpc --exclude='backups/*' $PARENT_DIR $FILE_BACKUP_DIR
}

function package_archive() {
  info "Compressing $WORKING_DIR into $TAR_FILE"
  tar cfz $TAR_FILE *
  info "Encrypting backup file $TAR_FILE"
   : ${ENCRYPTION_PASSWORD:="$ADMIN_PASSWORD"}
  printf '%s\n' "$ENCRYPTION_PASSWORD" | gpg --batch --yes --passphrase-fd 0 --symmetric --cipher-algo AES256 $TAR_FILE
  chmod 600 $TAR_FILE.gpg
  mv $TAR_FILE.gpg $BACKUP_DIR
  rm $TAR_FILE
  info "Backup of $SQL_DATABASE and fileset completed successfully"
  info "   Archive file: $BACKUP_DIR/$TAR_FILE.gpg"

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

  # Create directories
  mkdir -p $BACKUP_DIR
  mkdir -p $WORKING_DIR/sql
}

# ----------------------
# Main
# ----------------------

# print environment variables
info "Environment variables:"
info "  BACKUP_DIR: $BACKUP_DIR"
info "  DATESTAMP: $DATESTAMP"
info "  ENV_FILE: $ENV_FILE"
info "  WORKING_DIR: $WORKING_DIR"
info "  SQL_DUMP_ENV_FILE: $SQL_DUMP_ENV_FILE"
info "  TAR_FILE: $TAR_FILE"


trap 'cleanup' ERR

# stop SWIRL to get a consistent backup
# and to prevent auto restart of containers
systemctl stop swirl

check_environment
backup_db
backup_files
package_archive
cleanup

# Restart SWIRL service
systemctl start swirl