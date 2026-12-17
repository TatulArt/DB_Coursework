\set ON_ERROR_STOP on
BEGIN;
SELECT set_config('coursework.batch_name', :'batch_name', true),
       set_config('coursework.target_rows', :'target_rows', true);

DO $$
DECLARE
    batch_name TEXT := current_setting('coursework.batch_name');
    target_rows INTEGER := current_setting('coursework.target_rows')::INTEGER;
    existing_rows INTEGER;
    prefix TEXT;
    inserted_rows BIGINT;
    generated_rows BIGINT := 0;
BEGIN
    IF batch_name !~ '^[a-z][a-z0-9_-]{0,23}$' OR target_rows <= 0 OR target_rows % 10 <> 0 THEN
        RAISE EXCEPTION 'Имя набора должно быть коротким ASCII-идентификатором, объём — положительным и кратным 10';
    END IF;
    prefix := 'GEN-' || upper(batch_name) || '-';

    -- A batch is marked as loaded only if its transaction succeeds.
    INSERT INTO generated_data_batches VALUES (batch_name, target_rows)
    ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN
        SELECT batch.operational_rows INTO existing_rows FROM generated_data_batches AS batch
        WHERE batch.batch_name = current_setting('coursework.batch_name');
        IF existing_rows <> target_rows THEN
            RAISE EXCEPTION 'Набор % уже загружен с другим объёмом (% строк)', batch_name, existing_rows;
        END IF;
        RAISE NOTICE 'Набор % уже загружен (% операционных строк)', batch_name, existing_rows;
        RETURN;
    END IF;

    INSERT INTO categories (name)
    SELECT prefix || name FROM unnest(ARRAY['Канцелярия', 'Аксессуары', 'Товары для дома']) AS value(name);

    INSERT INTO products (category_id, name, sku, price)
    SELECT category.id, product.kind || ' ' || series.number, prefix || series.number,
           100 + series.number * 25
    FROM generate_series(1, 24) AS series(number)
    CROSS JOIN LATERAL (
        SELECT CASE WHEN series.number <= 8 THEN 'Канцелярия'
                    WHEN series.number <= 16 THEN 'Аксессуары'
                    ELSE 'Товары для дома' END AS kind
    ) AS product
    JOIN categories AS category ON category.name = prefix || product.kind;

    INSERT INTO warehouses (name, address)
    VALUES (prefix || 'Основной склад', 'Москва, Складская улица, 1'),
           (prefix || 'Дополнительный склад', 'Тверь, Промышленная улица, 2');

    INSERT INTO customers (full_name, email, registered_at)
    SELECT format('Покупатель %s %s', batch_name, group_number),
           prefix || group_number || '@generated.invalid',
           TIMESTAMPTZ '2025-11-01 09:00:00+03'
    FROM generate_series(1, target_rows / 10) AS series(group_number);
    GET DIAGNOSTICS inserted_rows = ROW_COUNT;
    generated_rows := generated_rows + inserted_rows;

    -- Each group contributes two orders, two lines per order and three payments/shipments in total.
    CREATE TEMP TABLE generated_orders ON COMMIT DROP AS
    SELECT series.group_number, scenario.slot, customer.id AS customer_id, warehouse.id AS warehouse_id,
           TIMESTAMPTZ '2025-12-01 10:00:00+03'
               + (series.group_number % 365) * INTERVAL '1 day'
               + scenario.slot * INTERVAL '1 hour' AS ordered_at,
           CASE WHEN scenario.slot = 1 THEN
               CASE series.group_number % 3 WHEN 0 THEN 'paid' WHEN 1 THEN 'shipped' ELSE 'delivered' END
               WHEN series.group_number % 5 = 0 THEN 'cancelled'
               ELSE 'new' END AS status,
           NULL::BIGINT AS order_id
    FROM generate_series(1, target_rows / 10) AS series(group_number)
    CROSS JOIN (VALUES (1), (2)) AS scenario(slot)
    JOIN customers AS customer ON customer.email = prefix || series.group_number || '@generated.invalid'
    JOIN warehouses AS warehouse ON warehouse.name = prefix ||
        CASE WHEN series.group_number % 4 = 0 THEN 'Дополнительный склад' ELSE 'Основной склад' END;

    WITH inserted AS (
        INSERT INTO orders (customer_id, ordered_at, status, delivery_address)
        SELECT customer_id, ordered_at, status, 'Улица Примерная, ' || ((group_number % 150) + 1)
        FROM pg_temp.generated_orders ORDER BY group_number, slot
        RETURNING id, customer_id, ordered_at
    )
    UPDATE pg_temp.generated_orders AS plan SET order_id = inserted.id
    FROM inserted WHERE (plan.customer_id, plan.ordered_at) = (inserted.customer_id, inserted.ordered_at);
    GET DIAGNOSTICS inserted_rows = ROW_COUNT;
    generated_rows := generated_rows + inserted_rows;

    CREATE TEMP TABLE generated_items ON COMMIT DROP AS
    SELECT plan.order_id, plan.warehouse_id, plan.status, product.id AS product_id,
           1 + ((plan.group_number + line.number) % 4) AS quantity, product.price
    FROM pg_temp.generated_orders AS plan
    CROSS JOIN (VALUES (0), (1)) AS line(number)
    JOIN products AS product ON product.sku = prefix ||
        (1 + ((plan.group_number::BIGINT * 7 + plan.slot * 3 + line.number * 5)
              % CASE WHEN plan.group_number % 4 = 0 THEN 24 ELSE 8 END));

    -- Pending orders retain inventory reservations. Completed and cancelled orders do not.
    INSERT INTO product_stock (warehouse_id, product_id, available_quantity, reserved_quantity)
    SELECT warehouse.id, product.id, 100 + product.id % 50, coalesce(reservations.quantity, 0)
    FROM warehouses AS warehouse
    CROSS JOIN products AS product
    LEFT JOIN (
        SELECT warehouse_id, product_id, sum(quantity) AS quantity
        FROM pg_temp.generated_items
        WHERE status IN ('new', 'paid')
        GROUP BY warehouse_id, product_id
    ) AS reservations ON (reservations.warehouse_id, reservations.product_id) = (warehouse.id, product.id)
    WHERE warehouse.name IN (prefix || 'Основной склад', prefix || 'Дополнительный склад')
      AND starts_with(product.sku, prefix);

    INSERT INTO order_items (order_id, product_id, warehouse_id, quantity, unit_price)
    SELECT order_id, product_id, warehouse_id, quantity, price FROM pg_temp.generated_items;
    GET DIAGNOSTICS inserted_rows = ROW_COUNT;
    generated_rows := generated_rows + inserted_rows;

    WITH totals AS (
        SELECT order_id, sum(quantity * price) AS amount FROM pg_temp.generated_items GROUP BY order_id
    ),
    payment_plan AS (
        SELECT plan.order_id, plan.ordered_at, totals.amount,
               CASE WHEN plan.status = 'paid' THEN 3 ELSE 2 END
                   - CASE WHEN plan.group_number % 5 = 1 THEN 1 ELSE 0 END AS payment_count
        FROM pg_temp.generated_orders AS plan JOIN totals USING (order_id)
        WHERE plan.slot = 1
    )
    INSERT INTO payments (order_id, amount, method, paid_at)
    SELECT plan.order_id,
           CASE WHEN step.number = plan.payment_count
                THEN plan.amount - trunc(plan.amount / plan.payment_count, 2) * (plan.payment_count - 1)
                ELSE trunc(plan.amount / plan.payment_count, 2) END,
           CASE step.number WHEN 1 THEN 'card' WHEN 2 THEN 'transfer' ELSE 'cash' END,
           plan.ordered_at + INTERVAL '10 minutes' * step.number / plan.payment_count
    FROM payment_plan AS plan CROSS JOIN LATERAL generate_series(1, plan.payment_count) AS step(number)
    UNION ALL
    SELECT order_id, 10.00, 'card', ordered_at + INTERVAL '5 minutes'
    FROM pg_temp.generated_orders WHERE slot = 2 AND group_number % 5 = 1;
    GET DIAGNOSTICS inserted_rows = ROW_COUNT;
    generated_rows := generated_rows + inserted_rows;

    INSERT INTO shipments (order_id, warehouse_id, tracking_number, carrier, status, shipped_at, delivered_at)
    SELECT order_id, warehouse_id, prefix || group_number, 'Учебная доставка', status,
           ordered_at + INTERVAL '30 minutes',
           CASE WHEN status = 'delivered' THEN ordered_at + INTERVAL '1 day' END
    FROM pg_temp.generated_orders WHERE status IN ('shipped', 'delivered');
    GET DIAGNOSTICS inserted_rows = ROW_COUNT;
    generated_rows := generated_rows + inserted_rows;

    INSERT INTO order_status_history (order_id, status, changed_at)
    SELECT plan.order_id, event.status, plan.ordered_at + event.delay
    FROM pg_temp.generated_orders AS plan
    CROSS JOIN LATERAL (
        VALUES ('new', INTERVAL '0 minutes', TRUE),
               ('paid', INTERVAL '10 minutes', plan.slot = 1),
               ('shipped', INTERVAL '30 minutes', plan.status IN ('shipped', 'delivered')),
               ('delivered', INTERVAL '1 day', plan.status = 'delivered'),
               ('cancelled', INTERVAL '5 minutes', plan.status = 'cancelled')
    ) AS event(status, delay, applies)
    WHERE event.applies;

    IF generated_rows <> target_rows THEN
        RAISE EXCEPTION 'Ожидалось % операционных строк, получено %', target_rows, generated_rows;
    END IF;
    PERFORM refresh_monthly_sales();
    RAISE NOTICE 'Набор % загружен: % операционных строк', batch_name, generated_rows;
END;
$$;

COMMIT;
ANALYZE;
SELECT batch_name, operational_rows, loaded_at FROM generated_data_batches WHERE batch_name = :'batch_name';
