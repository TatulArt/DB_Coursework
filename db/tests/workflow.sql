BEGIN;
SET LOCAL plpgsql.check_asserts = on;

DO $$
<<workflow>>
DECLARE
    customer_id BIGINT := (SELECT id FROM customers WHERE email = 'workflow@test.example');
    product_id BIGINT := (SELECT id FROM products WHERE sku = 'TEST-ITEM');
    warehouse_id BIGINT := (SELECT id FROM warehouses WHERE name = 'Тестовый склад');
    test_order BIGINT;
    item_id BIGINT;
    version_before INTEGER;
    audit_before BIGINT;
BEGIN
    test_order := create_order(customer_id, 'Тестовый адрес');
    ASSERT (SELECT status = 'new' AND amount_due = 0 FROM order_summary WHERE order_id = test_order),
        'Новый заказ должен быть пустым и иметь статус new';
    ASSERT (SELECT array_agg(status::TEXT) = ARRAY['new']
            FROM order_status_history WHERE order_id = test_order),
        'При создании заказа должна появиться первая запись истории';

    BEGIN
        PERFORM reserve_order_item(test_order, product_id, warehouse_id, 2);
        RAISE EXCEPTION 'Недостаток товара не обнаружен' USING ERRCODE = 'XX000';
    EXCEPTION WHEN raise_exception THEN
        ASSERT SQLERRM LIKE 'Недостаточно товара %';
    END;

    item_id := reserve_order_item(test_order, product_id, warehouse_id, 1);
    ASSERT (SELECT quantity = 1 AND unit_price = 100
            FROM order_items AS item WHERE item.id = item_id),
        'Позиция должна сохранить количество и цену';

    PERFORM change_order_status(test_order, 'cancelled');
    ASSERT (SELECT status = 'cancelled' AND amount_due = 0 FROM order_summary WHERE order_id = test_order),
        'У отменённого заказа не должно быть суммы к оплате';
    ASSERT (SELECT (available_quantity, reserved_quantity) = (1, 0)
            FROM product_stock AS stock WHERE stock.product_id = workflow.product_id),
        'Отмена должна вернуть товар в доступный остаток';

    BEGIN
        PERFORM register_payment(test_order, 50, 'card');
        RAISE EXCEPTION 'Оплата отменённого заказа прошла' USING ERRCODE = 'XX000';
    EXCEPTION WHEN raise_exception THEN
        ASSERT SQLERRM = 'Оплата разрешена только для нового заказа';
    END;

    test_order := create_order(customer_id, 'Тестовый адрес');
    PERFORM reserve_order_item(test_order, product_id, warehouse_id, 1);

    BEGIN
        PERFORM change_order_status(test_order, 'delivered');
        RAISE EXCEPTION 'Переход из new в delivered прошёл' USING ERRCODE = 'XX000';
    EXCEPTION WHEN raise_exception THEN
        ASSERT SQLERRM LIKE 'Недопустимый переход заказа %';
    END;

    PERFORM register_payment(test_order, 40, 'card');
    ASSERT (SELECT status = 'new' AND paid_total = 40 AND amount_due = 60
            FROM order_summary WHERE order_id = test_order),
        'Частичная оплата должна уменьшить долг и сохранить статус new';

    BEGIN
        PERFORM register_payment(test_order, 61, 'cash');
        RAISE EXCEPTION 'Переплата прошла' USING ERRCODE = 'XX000';
    EXCEPTION WHEN raise_exception THEN
        ASSERT SQLERRM = 'Платёж превышает сумму к оплате';
    END;

    ASSERT (SELECT payment_count = 1 AND paid_total = 40 AND amount_due = 60
            FROM order_summary WHERE order_id = test_order),
        'Отказ в переплате не должен менять платежи и долг';

    PERFORM register_payment(test_order, 60, 'cash');
    ASSERT (SELECT status = 'paid' AND paid_total = 100 AND payment_count = 2 AND amount_due = 0
            FROM order_summary WHERE order_id = test_order),
        'Полная оплата должна закрыть долг и перевести заказ в paid';

    SELECT version INTO version_before FROM orders WHERE id = test_order;
    SELECT count(*) INTO audit_before FROM audit_log;
    BEGIN
        PERFORM change_order_status(test_order, 'shipped');
        RAISE EXCEPTION 'Отправление без номера отслеживания создано' USING ERRCODE = 'XX000';
    EXCEPTION WHEN not_null_violation THEN
        ASSERT SQLERRM LIKE '%tracking_number%';
    END;
    ASSERT (SELECT status = 'paid' AND version = version_before FROM orders WHERE id = test_order)
       AND NOT EXISTS (SELECT 1 FROM shipments WHERE order_id = test_order)
       AND (SELECT count(*) = 2 FROM order_status_history WHERE order_id = test_order)
       AND (SELECT count(*) = audit_before FROM audit_log)
       AND (SELECT (available_quantity, reserved_quantity) = (0, 1)
            FROM product_stock AS stock WHERE stock.product_id = workflow.product_id),
        'Ошибка при создании отправления должна откатить все изменения операции';

    PERFORM change_order_status(test_order, 'shipped', NULL, 'TEST-TRACK', 'Тест');
    PERFORM change_order_status(test_order, 'delivered');
    ASSERT (SELECT status = 'delivered' AND shipment_status = 'delivered'
                   AND delivered_at >= shipped_at
            FROM order_summary WHERE order_id = test_order),
        'Заказ и отправление должны быть доставлены';
    ASSERT (SELECT (available_quantity, reserved_quantity) = (0, 0)
            FROM product_stock AS stock WHERE stock.product_id = workflow.product_id),
        'Отправка должна списать резерв';
    ASSERT (SELECT array_agg(status::TEXT ORDER BY changed_at) = ARRAY['new', 'paid', 'shipped', 'delivered']
            FROM order_status_history WHERE order_id = test_order),
        'История должна содержать все переходы по порядку';
    ASSERT EXISTS (
        SELECT 1 FROM audit_log
        WHERE table_name = 'product_stock' AND operation = 'UPDATE'
          AND record_key = jsonb_build_object('warehouse_id', warehouse_id, 'product_id', product_id)
          AND old_data ->> 'reserved_quantity' = '1' AND new_data ->> 'reserved_quantity' = '0'
    ), 'В аудите должно быть видно изменение резерва';
END;
$$;

ROLLBACK;
