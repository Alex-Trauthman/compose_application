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

UPSTREAM_HOST=${REPLICATION_UPSTREAM_HOST:-db-master}

if [ "$UPSTREAM_HOST" = "db-replica1" ]; then
    # db-failover: Keep idle, only copy from db-replica1 when db-master falls
    echo "db-failover node waiting for db-master (172.18.0.2) to boot..."
    
    # 1. Wait until db-master is online
    until pg_isready -h 172.18.0.2 -p 5432 -U user -d sddb -t 2 >/dev/null 2>&1; do
        sleep 2
    done
    
    echo "db-master is online! db-failover is now monitoring it..."
    
    # 2. Wait until db-master goes offline
    until ! pg_isready -h 172.18.0.2 -p 5432 -U user -d sddb -t 2 >/dev/null 2>&1; do
        sleep 2
    done
    
    echo "db-master is offline! Preparing db-failover by copying from db-replica1..."
    
    # Wait for db-replica1 to be ready and healthy to copy from it
    until pg_isready -h db-replica1 -p 5432 -U user -d sddb -t 2 >/dev/null 2>&1; do
        echo "Waiting for db-replica1 to be ready..."
        sleep 2
    done
    
    # Clear directory and perform pg_basebackup (without --write-recovery-conf)
    rm -rf "$PGDATA"/*
    export PGPASSWORD='rep_password'
    pg_basebackup -h db-replica1 -D "$PGDATA" -U replicator -v -P -X stream
    
    echo "pg_basebackup from db-replica1 completed successfully."
    # Ensure it starts as primary, not standby (replica)
    rm -f "$PGDATA/standby.signal"
    chmod 700 "$PGDATA"
    echo "Starting PostgreSQL as Primary..."
    exec docker-entrypoint.sh postgres
fi

# Standard Replica Setup (db-replica1)
# Wait for master to be ready and healthy
until pg_isready -h "$UPSTREAM_HOST" -U user -d sddb; do
  echo "Waiting for replication upstream database ($UPSTREAM_HOST) to be ready..."
  sleep 2
done

# Check if the data directory is empty
if [ ! -s "$PGDATA/PG_VERSION" ]; then
    echo "Data directory is empty, performing pg_basebackup from $UPSTREAM_HOST..."
    rm -rf "$PGDATA"/*
    export PGPASSWORD='rep_password'
    pg_basebackup -h "$UPSTREAM_HOST" -D "$PGDATA" -U replicator -v -P -X stream --write-recovery-conf
    echo "pg_basebackup completed successfully."
else
    echo "Data directory already contains a database, skipping pg_basebackup."
fi

# Ensure correct permissions
chmod 700 "$PGDATA"

echo "Starting PostgreSQL..."
# We use exec to replace the current process with the original entrypoint
exec docker-entrypoint.sh postgres
