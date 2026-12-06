BEGIN;
SET LOCAL plpgsql.check_asserts = on;

DO $$
DECLARE
    buyer BIGINT := (SELECT id FROM customers WHERE email = 'workflow@test.example');
    first_product BIGINT := (SELECT id FROM products WHERE sku = 'TEST-ITEM');
    first_warehouse BIGINT := (SELECT id FROM warehouses WHERE name = 'Тестовый склад');
    second_product BIGINT;
    second_warehouse BIGINT;
    imported_order BIGINT;
BEGIN
    INSERT INTO warehouses (name, address) VALUES ('Второй склад', 'Адрес')
    RETURNING id INTO second_warehouse;
    INSERT INTO products (category_id, name, sku, price)
    SELECT category_id, 'Второй товар', 'TEST-SECOND', 100 FROM products WHERE id = first_product
    RETURNING id INTO second_product;
    INSERT INTO product_stock (warehouse_id, product_id, available_quantity)
    VALUES (second_warehouse, second_product, 1);

    BEGIN
        PERFORM choose_order_warehouse(ARRAY[first_product, second_product], ARRAY[1, 1]);
        RAISE EXCEPTION 'Заказ разделился между складами' USING ERRCODE = 'XX000';
    EXCEPTION WHEN raise_exception THEN
        ASSERT SQLERRM LIKE '%не хватает товара для всего заказа';
    END;

    INSERT INTO product_stock (warehouse_id, product_id, available_quantity)
    VALUES (second_warehouse, first_product, 2);
    ASSERT choose_order_warehouse(ARRAY[first_product, second_product], ARRAY[2, 1]) = second_warehouse;

    imported_order := create_order(buyer, 'Импортированный заказ');
    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (imported_order, first_product, 2, 25);
    PERFORM register_payment(imported_order, 50, 'card');

    BEGIN
        PERFORM change_order_status(imported_order, 'shipped');
        RAISE EXCEPTION 'Отправление без трека создано' USING ERRCODE = 'XX000';
    EXCEPTION WHEN not_null_violation THEN
        ASSERT SQLERRM LIKE '%tracking_number%';
    END;
    ASSERT (SELECT warehouse_id IS NULL FROM order_items WHERE order_id = imported_order);
    ASSERT (SELECT (available_quantity, reserved_quantity) = (2, 0) FROM product_stock
            WHERE (warehouse_id, product_id) = (second_warehouse, first_product));
    ASSERT (SELECT status = 'paid' FROM orders WHERE id = imported_order);

    PERFORM change_order_status(imported_order, 'shipped', NULL, 'TEST-IMPORTED', 'Тест');
    ASSERT (SELECT warehouse_id = second_warehouse AND unit_price = 25
            FROM order_items WHERE order_id = imported_order);
    ASSERT (SELECT status = 'shipped' AND shipping_warehouse_id = second_warehouse AND paid_total = 50
            FROM order_summary WHERE order_id = imported_order);
    ASSERT (SELECT (available_quantity, reserved_quantity) = (0, 0) FROM product_stock
            WHERE (warehouse_id, product_id) = (second_warehouse, first_product));
    PERFORM change_order_status(imported_order, 'delivered');
END;
$$;

ROLLBACK;
