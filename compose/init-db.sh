#!/usr/bin/env bash
(
    set -eu
    for migration in /coursework/db/migrations/*.sql; do
        psql -X -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" -f "$migration"
    done
    psql -X -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
        -f /coursework/db/seeds/001_demo_data.sql
)
