BEGIN;
SET LOCAL plpgsql.check_asserts = on;

DO $$
DECLARE
    buyer BIGINT := (SELECT id FROM customers WHERE email = 'workflow@test.example');
    product BIGINT := (SELECT id FROM products WHERE sku = 'TEST-ITEM');
    category BIGINT := (SELECT category_id FROM products WHERE id = product);
    warehouse BIGINT := (SELECT id FROM warehouses WHERE name = 'Тестовый склад');
    second_product BIGINT;
    partial_order BIGINT;
    cancelled_order BIGINT;
    paid_order BIGINT;
    reserved_order BIGINT;
    before_refresh TIMESTAMPTZ;
    refreshed TIMESTAMPTZ;
BEGIN
    INSERT INTO products (category_id, name, sku, price)
    VALUES (category, 'Товар для отчёта', 'REPORT-ITEM', 100)
    RETURNING id INTO second_product;

    -- This UTC timestamp is already February in Moscow.
    INSERT INTO orders (customer_id, delivery_address, ordered_at)
    VALUES (buyer, 'Адрес', '2026-01-31 21:00:00+00')
    RETURNING id INTO partial_order;
    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (partial_order, product, 2, 30), (partial_order, second_product, 1, 40);
    PERFORM register_payment(partial_order, 10, 'card');
    PERFORM register_payment(partial_order, 15, 'cash');

    INSERT INTO orders (customer_id, delivery_address, ordered_at)
    VALUES (buyer, 'Адрес', '2026-02-02 12:00:00+00') RETURNING id INTO cancelled_order;
    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (cancelled_order, product, 4, 20);
    PERFORM change_order_status(cancelled_order, 'cancelled');

    INSERT INTO orders (customer_id, delivery_address, ordered_at)
    VALUES (buyer, 'Адрес', '2026-01-08 12:00:00+00') RETURNING id INTO paid_order;
    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (paid_order, product, 1, 100);
    PERFORM register_payment(paid_order, 100, 'card');

    -- Receivables: two payments total 25, two lines total 100. Only this order owes money.
    ASSERT (SELECT count(*) = 1 FROM outstanding_orders);
    ASSERT (SELECT (order_total, paid_total, amount_due) = (100, 25, 75)
            FROM outstanding_orders WHERE order_id = partial_order),
        'Задолженность должна быть 75 без умножения строк оплат и позиций';

    -- Verify the stored data, not just the source view.
    ASSERT NOT EXISTS (SELECT 1 FROM monthly_category_sales_snapshot);
    SELECT refreshed_at INTO before_refresh FROM monthly_sales_refresh_state;
    refreshed := refresh_monthly_sales();
    ASSERT refreshed >= before_refresh
       AND refreshed = (SELECT refreshed_at FROM monthly_sales_refresh_state);
    ASSERT (SELECT count(*) = 2 FROM monthly_category_sales_snapshot);
    ASSERT (SELECT (order_count, units, ordered_amount, max_unit_price) = (1, 3, 100, 40)
            FROM monthly_category_sales_snapshot WHERE month_start = '2026-02-01'),
        'Февраль должен содержать один заказ на 100 без отменённого заказа';
    ASSERT (SELECT (order_count, units, ordered_amount, max_unit_price) = (1, 1, 100, 100)
            FROM monthly_category_sales_snapshot WHERE month_start = '2026-01-01'),
        'Январские продажи должны учитываться отдельно';

    -- Inventory is live and reports a reservation separately from available units.
    reserved_order := create_order(buyer, 'Адрес');
    PERFORM reserve_order_item(reserved_order, product, warehouse, 1);
    ASSERT (SELECT (available_quantity, reserved_quantity) = (0, 1)
            FROM warehouse_inventory WHERE warehouse_id = warehouse AND product_id = product),
        'Остатки должны показывать один резерв и ноль доступных единиц';
    PERFORM change_order_status(reserved_order, 'cancelled');
    ASSERT (SELECT (available_quantity, reserved_quantity) = (1, 0)
            FROM warehouse_inventory WHERE warehouse_id = warehouse AND product_id = product),
        'После отмены единица возвращается в доступный остаток';
END;
$$;

ROLLBACK;
