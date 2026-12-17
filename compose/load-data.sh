#!/usr/bin/env bash
set -eu

compose() {
    docker compose -f compose/compose.yaml "$@"
}

query() {
    compose exec -T db psql -X -v ON_ERROR_STOP=1 -U coursework "$@"
}

load() {
    query -d "$1" -v batch_name="$2" -v target_rows="$3" < db/seeds/generate_data.sql
}

case "${1:-}" in
    main)
        if [ "$(query -d coursework -Atc "SELECT to_regclass('public.generated_data_batches') IS NULL")" = t ]; then
            query -d coursework < db/migrations/008_generated_data_batches.sql
        fi
        load coursework main 1000
        ;;
    benchmark)
        if [ "$(query -d postgres -Atc "SELECT count(*) FROM pg_database WHERE datname = 'coursework_benchmark'")" = 0 ]; then
            # Publish the benchmark database name only after the schema and dataset are ready.
            temporary_db="coursework_benchmark_build_$$"
            compose exec -T db createdb -U coursework "$temporary_db"
            trap 'compose exec -T db dropdb -U coursework --if-exists "$temporary_db" >/dev/null' EXIT
            for migration in db/migrations/*.sql; do
                query -d "$temporary_db" < "$migration"
            done
            load "$temporary_db" benchmark 100000
            query -d postgres -c "ALTER DATABASE $temporary_db RENAME TO coursework_benchmark"
            trap - EXIT
        else
            load coursework_benchmark benchmark 100000
        fi
        ;;
    *)
        echo 'Укажите набор main или benchmark.' >&2
        exit 2
        ;;
esac
