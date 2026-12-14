#!/usr/bin/env bash
set -eu

if [ -z "${PGADMIN_PASSWORD:-}" ]; then
    if [ ! -t 0 ]; then
        printf '%s\n' 'Передайте PGADMIN_PASSWORD в окружении или запустите make db-admin в терминале.' >&2
        exit 1
    fi
    read -r -s -p 'Пароль для страницы pgAdmin: ' PGADMIN_PASSWORD
    printf '\n'
fi
if [ -z "$PGADMIN_PASSWORD" ]; then
    printf '%s\n' 'Пароль pgAdmin не может быть пустым.' >&2
    exit 1
fi

export PGADMIN_PASSWORD
docker compose -f compose/compose.yaml up --build --wait --wait-timeout 120 pgadmin
printf '%s\n' 'pgAdmin: http://127.0.0.1:5050' 'Логин: db-admin@example.com'
