#!/bin/bash
set -e

echo "Configuring Master Replication..."

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<-EOSQL
    CREATE USER replicator WITH REPLICATION ENCRYPTED PASSWORD 'rep_password';
    CREATE TABLE IF NOT EXISTS registros (
        id SERIAL PRIMARY KEY,
        data TEXT,
        criado_em TIMESTAMP DEFAULT CURRENT_TIMESTAMP
    );
EOSQL

# Allow replication connections
echo "host replication replicator 0.0.0.0/0 md5" >> "$PGDATA/pg_hba.conf"

# Reload configuration to apply pg_hba.conf changes
pg_ctl reload
