#!/bin/bash
set -e

echo "Configuring Master Replication..."

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<-EOSQL
    CREATE USER replicator WITH REPLICATION ENCRYPTED PASSWORD 'rep_password';
    CREATE TABLE IF NOT EXISTS registros (
        id SERIAL PRIMARY KEY,
        nome TEXT,
        ip TEXT,
        data TEXT,
        aceita_compartilhar BOOLEAN DEFAULT FALSE,
        criado_em TIMESTAMP DEFAULT CURRENT_TIMESTAMP
    );
EOSQL

# Allow replication connections
echo "host replication replicator 0.0.0.0/0 md5" >> "$PGDATA/pg_hba.conf"

# Enable logging of all statements
echo "log_statement = 'all'" >> "$PGDATA/postgresql.conf"
echo "log_duration = on" >> "$PGDATA/postgresql.conf"

# Reload configuration to apply changes
pg_ctl reload
