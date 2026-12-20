DB ?= coursework
DB_USER ?= postgres
HOST ?= localhost
PORT ?= 5432
DATE_FROM ?= 2026-08-01
DATE_TO ?= 2026-12-01
REF_DATE ?= 2026-11-02
API_PORT ?= 8000
UI_PORT ?= 8501
COMPOSE = docker compose -f compose/compose.yaml
PSQL = psql -U $(DB_USER) -h $(HOST) -p $(PORT)

.PHONY: all createdb reset migrate seed check rebuild reports test run stop logs refresh-reports data benchmark-data benchmark-plans db-admin

all: seed
	$(MAKE) check

createdb:
	@$(PSQL) -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$(DB)'" | grep -q 1 || $(PSQL) -d postgres -c "CREATE DATABASE $(DB)"

reset:
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -c "DROP SCHEMA public CASCADE; CREATE SCHEMA public;"

migrate: createdb
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/migrations/001_initial_schema.sql
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/migrations/002_order_item_warehouse.sql
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/migrations/003_reserve_order_item.sql
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/migrations/004_order_workflow.sql
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/migrations/005_reporting_views.sql
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/migrations/006_automatic_order_warehouse.sql
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/migrations/007_monthly_sales_snapshot.sql
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/migrations/008_generated_data_batches.sql
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/migrations/009_reporting_indexes.sql

seed: migrate
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/seeds/001_demo_data.sql

check:
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -c "SELECT 'customers' AS table_name, count(*) FROM customers UNION ALL SELECT 'products', count(*) FROM products UNION ALL SELECT 'orders', count(*) FROM orders UNION ALL SELECT 'order_items', count(*) FROM order_items UNION ALL SELECT 'payments', count(*) FROM payments UNION ALL SELECT 'shipments', count(*) FROM shipments ORDER BY table_name;"

rebuild: createdb
	$(MAKE) reset
	$(MAKE) all

reports:
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -v date_from="$(DATE_FROM)" -v date_to="$(DATE_TO)" \
	    -v ref_date="$(REF_DATE)" -f db/queries/analytics.sql

refresh-reports:
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -c "SELECT refresh_monthly_sales();"

test:
	PGHOST="$(HOST)" PGPORT="$(PORT)" PGUSER="$(DB_USER)" python3 db/tests/run.py

run:
	API_PORT="$(API_PORT)" UI_PORT="$(UI_PORT)" $(COMPOSE) up --build --wait --wait-timeout 120
	@printf 'Streamlit: http://127.0.0.1:%s\nFastAPI:   http://127.0.0.1:%s/docs\n' "$(UI_PORT)" "$(API_PORT)"

stop:
	$(COMPOSE) --profile db-admin down

logs:
	$(COMPOSE) logs --follow

data:
	bash compose/load-data.sh main

benchmark-data:
	bash compose/load-data.sh benchmark

benchmark-plans:
	python3 db/benchmarks/run.py

db-admin:
	bash compose/start-db-admin.sh
