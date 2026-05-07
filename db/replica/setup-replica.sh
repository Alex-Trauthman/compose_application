#!/bin/bash
set -e

# If running as root, ensure permissions and re-run as postgres user
if [ "$(id -u)" = '0' ]; then
    mkdir -p "$PGDATA"
    chown -R postgres:postgres "$PGDATA"
    chmod 700 "$PGDATA"
    exec gosu postgres "$0" "$@"
fi

echo "Starting Replica Setup as user $(whoami)..."

# Wait for master to be ready and healthy
until pg_isready -h db-master -U user -d sddb; do
  echo "Waiting for master database to be ready..."
  sleep 2
done

# Check if the data directory is empty
if [ ! -s "$PGDATA/PG_VERSION" ]; then
    echo "Data directory is empty, performing pg_basebackup from db-master..."
    
    # Clear directory just in case there are some hidden files
    # We are postgres user now, so we can only delete what we own
    rm -rf "$PGDATA"/*
    
    # Use PGPASSWORD for authentication
    export PGPASSWORD='rep_password'
    
    pg_basebackup -h db-master -D "$PGDATA" -U replicator -v -P -X stream --write-recovery-conf
    
    echo "pg_basebackup completed successfully."
else
    echo "Data directory already contains a database, skipping pg_basebackup."
fi

# Ensure correct permissions
chmod 700 "$PGDATA"

echo "Starting PostgreSQL..."
# We use exec to replace the current process with the original entrypoint
exec docker-entrypoint.sh postgres
