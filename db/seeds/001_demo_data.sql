BEGIN;

CREATE TEMP TABLE customers (
    id INTEGER GENERATED ALWAYS AS IDENTITY,
    full_name VARCHAR(100) NOT NULL,
    email VARCHAR(255) NOT NULL,
    phone VARCHAR(20),
    registered_at TIMESTAMPTZ NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE categories (
    id INTEGER GENERATED ALWAYS AS IDENTITY,
    name VARCHAR(100) NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE products (
    id INTEGER GENERATED ALWAYS AS IDENTITY,
    category_id INTEGER NOT NULL,
    name VARCHAR(200) NOT NULL,
    sku VARCHAR(50) NOT NULL,
    price NUMERIC(10,2) NOT NULL,
    stock INTEGER NOT NULL DEFAULT 0
) ON COMMIT DROP;
CREATE TEMP TABLE orders (
    id INTEGER GENERATED ALWAYS AS IDENTITY,
    customer_id INTEGER NOT NULL,
    ordered_at TIMESTAMPTZ NOT NULL,
    status VARCHAR(20) NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE order_items (
    id INTEGER GENERATED ALWAYS AS IDENTITY,
    order_id INTEGER NOT NULL,
    product_id INTEGER NOT NULL,
    quantity INTEGER NOT NULL,
    unit_price NUMERIC(10,2) NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE payments (
    id INTEGER GENERATED ALWAYS AS IDENTITY,
    order_id INTEGER NOT NULL,
    amount NUMERIC(10,2) NOT NULL,
    method VARCHAR(20) NOT NULL,
    paid_at TIMESTAMPTZ NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE order_status_history (
    id INTEGER GENERATED ALWAYS AS IDENTITY,
    order_id INTEGER NOT NULL,
    status VARCHAR(20) NOT NULL,
    changed_at TIMESTAMPTZ NOT NULL,
    comment TEXT
) ON COMMIT DROP;

\ir legacy/data.sql
\ir legacy/data_extra.sql

INSERT INTO public.employees (full_name, email, role) VALUES
    ('Алексей Смирнов', 'a.smirnov@shop.example', 'manager'),
    ('Ольга Волкова', 'o.volkova@shop.example', 'warehouse'),
    ('Ирина Крылова', 'i.krylova@shop.example', 'admin');

INSERT INTO public.warehouses (name, address) VALUES
    ('Основной склад', 'Москва, ул. Складская, 1'),
    ('Резервный склад', 'Москва, ул. Логистическая, 10');

INSERT INTO public.customers (id, full_name, email, phone, registered_at)
OVERRIDING SYSTEM VALUE
SELECT id, full_name, email, phone, registered_at FROM pg_temp.customers ORDER BY id;
SELECT setval(pg_get_serial_sequence('public.customers', 'id'), (SELECT max(id) FROM pg_temp.customers));

INSERT INTO public.categories (id, name)
OVERRIDING SYSTEM VALUE
SELECT id, name FROM pg_temp.categories ORDER BY id;
SELECT setval(pg_get_serial_sequence('public.categories', 'id'), (SELECT max(id) FROM pg_temp.categories));

INSERT INTO public.products (id, category_id, name, sku, price)
OVERRIDING SYSTEM VALUE
SELECT id, category_id, name, sku, price FROM pg_temp.products ORDER BY id;
SELECT setval(pg_get_serial_sequence('public.products', 'id'), (SELECT max(id) FROM pg_temp.products));

INSERT INTO public.product_stock (warehouse_id, product_id, available_quantity, reserved_quantity)
SELECT 1, id, stock, 0 FROM pg_temp.products ORDER BY id;
INSERT INTO public.product_stock (warehouse_id, product_id, available_quantity, reserved_quantity)
SELECT 2, id, 0, 0 FROM pg_temp.products WHERE id IN (1, 2, 9);

INSERT INTO public.orders (id, customer_id, created_by_employee_id, ordered_at, status, delivery_address)
OVERRIDING SYSTEM VALUE
SELECT id, customer_id, 1, ordered_at, status,
       'Москва, ул. Доставочная, ' || ((id - 1) % 50 + 1)::text
FROM pg_temp.orders ORDER BY id;
SELECT setval(pg_get_serial_sequence('public.orders', 'id'), (SELECT max(id) FROM pg_temp.orders));

INSERT INTO public.order_items (id, order_id, product_id, quantity, unit_price)
OVERRIDING SYSTEM VALUE
SELECT id, order_id, product_id, quantity, unit_price FROM pg_temp.order_items ORDER BY id;
SELECT setval(pg_get_serial_sequence('public.order_items', 'id'), (SELECT max(id) FROM pg_temp.order_items));

INSERT INTO public.payments (id, order_id, amount, method, paid_at, confirmed_by_employee_id)
OVERRIDING SYSTEM VALUE
SELECT id, order_id, amount, method, paid_at, 1 FROM pg_temp.payments ORDER BY id;
SELECT setval(pg_get_serial_sequence('public.payments', 'id'), (SELECT max(id) FROM pg_temp.payments));

INSERT INTO public.order_status_history (id, order_id, changed_by_employee_id, status, changed_at, comment)
OVERRIDING SYSTEM VALUE
SELECT id, order_id, 1, status, changed_at, comment FROM pg_temp.order_status_history ORDER BY id;
SELECT setval(pg_get_serial_sequence('public.order_status_history', 'id'), (SELECT max(id) FROM pg_temp.order_status_history));

INSERT INTO public.shipments (order_id, warehouse_id, tracking_number, carrier, status, shipped_at, delivered_at)
SELECT DISTINCT ON (o.id)
       o.id, 1, 'TRK-' || lpad(o.id::text, 6, '0'), 'СДЭК',
       CASE WHEN o.status = 'delivered' THEN 'delivered'
            WHEN o.status = 'shipped' THEN 'shipped'
       END,
       h.shipped_at, h.delivered_at
FROM pg_temp.orders o
JOIN LATERAL (
    SELECT min(CASE WHEN status = 'shipped' THEN changed_at END) AS shipped_at,
           min(CASE WHEN status = 'delivered' THEN changed_at END) AS delivered_at
    FROM pg_temp.order_status_history h
    WHERE h.order_id = o.id
) h ON h.shipped_at IS NOT NULL
WHERE o.status IN ('shipped', 'delivered')
ORDER BY o.id;

SELECT refresh_monthly_sales();

COMMIT;
