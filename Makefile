DB ?= coursework
DB_USER ?= postgres
HOST ?= localhost
PORT ?= 5432
PSQL = psql -U $(DB_USER) -h $(HOST) -p $(PORT)

.PHONY: all createdb reset migrate seed check rebuild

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

seed: migrate
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -f db/seeds/001_demo_data.sql

check:
	$(PSQL) -d $(DB) -v ON_ERROR_STOP=1 -c "SELECT 'customers' AS table_name, count(*) FROM customers UNION ALL SELECT 'products', count(*) FROM products UNION ALL SELECT 'orders', count(*) FROM orders UNION ALL SELECT 'order_items', count(*) FROM order_items UNION ALL SELECT 'payments', count(*) FROM payments UNION ALL SELECT 'shipments', count(*) FROM shipments ORDER BY table_name;"

rebuild: createdb
	$(MAKE) reset
	$(MAKE) all

