BEGIN;

CREATE OR REPLACE FUNCTION reserve_order_item(
    p_order_id BIGINT,
    p_product_id BIGINT,
    p_warehouse_id BIGINT,
    p_quantity INTEGER
) RETURNS BIGINT
LANGUAGE plpgsql AS $$
DECLARE
    order_status VARCHAR(20);
    product_price NUMERIC(10, 2);
    item_id BIGINT;
BEGIN
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Количество должно быть положительным';
    END IF;

    SELECT status INTO order_status FROM orders WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Заказ % не найден', p_order_id;
    END IF;
    IF order_status <> 'new' THEN
        RAISE EXCEPTION 'Позиции можно добавлять только в новый заказ';
    END IF;

    IF EXISTS (
        SELECT 1 FROM payments WHERE order_id = p_order_id
    ) THEN
        RAISE EXCEPTION 'Состав заказа с оплатой уже зафиксирован';
    END IF;
    IF EXISTS (
        SELECT 1 FROM order_items
        WHERE order_id = p_order_id AND warehouse_id <> p_warehouse_id
    ) THEN
        RAISE EXCEPTION 'Все резервы заказа должны быть на одном складе';
    END IF;

    SELECT price INTO product_price FROM products
    WHERE id = p_product_id AND is_active FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Активный товар % не найден', p_product_id;
    END IF;

    UPDATE product_stock
    SET available_quantity = available_quantity - p_quantity,
        reserved_quantity = reserved_quantity + p_quantity,
        updated_at = clock_timestamp()
    WHERE warehouse_id = p_warehouse_id AND product_id = p_product_id
      AND available_quantity >= p_quantity
      AND EXISTS (SELECT 1 FROM warehouses WHERE id = p_warehouse_id AND is_active);
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Недостаточно товара % на активном складе %', p_product_id, p_warehouse_id;
    END IF;

    INSERT INTO order_items (order_id, product_id, warehouse_id, quantity, unit_price)
    VALUES (p_order_id, p_product_id, p_warehouse_id, p_quantity, product_price)
    RETURNING id INTO item_id;
    UPDATE orders SET version = version + 1 WHERE id = p_order_id;
    RETURN item_id;
END;
$$;

CREATE FUNCTION create_order(
    p_customer_id BIGINT,
    p_delivery_address TEXT,
    p_employee_id BIGINT DEFAULT NULL
) RETURNS BIGINT
LANGUAGE plpgsql AS $$
DECLARE
    order_row orders%ROWTYPE;
BEGIN
    INSERT INTO orders (customer_id, delivery_address, created_by_employee_id)
    VALUES (p_customer_id, p_delivery_address, p_employee_id)
    RETURNING * INTO order_row;

    INSERT INTO order_status_history (order_id, status, changed_at, changed_by_employee_id)
    VALUES (order_row.id, order_row.status, order_row.ordered_at, p_employee_id);

    RETURN order_row.id;
END;
$$;

CREATE FUNCTION register_payment(
    p_order_id BIGINT,
    p_amount NUMERIC,
    p_method TEXT,
    p_employee_id BIGINT DEFAULT NULL
) RETURNS BIGINT
LANGUAGE plpgsql AS $$
DECLARE
    order_status TEXT;
    order_total NUMERIC;
    paid_total NUMERIC;
    payment_id BIGINT;
    payment_time TIMESTAMPTZ;
BEGIN
    IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 99999999.99
       OR p_amount <> round(p_amount, 2) THEN
        RAISE EXCEPTION 'Укажите положительную сумму платежа с точностью до копейки';
    END IF;

    SELECT status INTO order_status FROM orders WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND OR order_status <> 'new' THEN
        RAISE EXCEPTION 'Оплата разрешена только для нового заказа';
    END IF;

    SELECT COALESCE(sum(quantity * unit_price), 0) INTO order_total
    FROM order_items WHERE order_id = p_order_id;
    SELECT COALESCE(sum(amount), 0) INTO paid_total
    FROM payments WHERE order_id = p_order_id;
    IF p_amount > order_total - paid_total THEN
        RAISE EXCEPTION 'Платёж превышает сумму к оплате';
    END IF;

    INSERT INTO payments (order_id, amount, method, paid_at, confirmed_by_employee_id)
    VALUES (p_order_id, p_amount, p_method, clock_timestamp(), p_employee_id)
    RETURNING id, paid_at INTO payment_id, payment_time;

    UPDATE orders
    SET version = version + 1,
        status = CASE WHEN paid_total + p_amount = order_total THEN 'paid' ELSE status END
    WHERE id = p_order_id;

    IF paid_total + p_amount = order_total THEN
        INSERT INTO order_status_history (order_id, status, changed_at, changed_by_employee_id)
        SELECT p_order_id, 'paid', greatest(payment_time, max(changed_at) + interval '1 microsecond'), p_employee_id
        FROM order_status_history WHERE order_id = p_order_id;
    END IF;
    RETURN payment_id;
END;
$$;

CREATE FUNCTION change_order_status(
    p_order_id BIGINT,
    p_status TEXT,
    p_employee_id BIGINT DEFAULT NULL,
    p_tracking_number TEXT DEFAULT NULL,
    p_carrier TEXT DEFAULT NULL
) RETURNS VOID
LANGUAGE plpgsql AS $$
DECLARE
    order_status TEXT;
    stock_item RECORD;
    shipping_warehouse BIGINT;
    event_time TIMESTAMPTZ;
BEGIN
    SELECT status INTO order_status FROM orders WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Заказ % не найден', p_order_id;
    END IF;

    IF p_status = 'cancelled' AND order_status = 'new' THEN
        IF EXISTS (SELECT 1 FROM payments WHERE order_id = p_order_id) THEN
            RAISE EXCEPTION 'Заказ с оплатой требует возврата средств';
        END IF;
    ELSIF p_status = 'paid' AND order_status = 'new' THEN
        IF NOT EXISTS (SELECT 1 FROM order_items WHERE order_id = p_order_id)
           OR EXISTS (SELECT 1 FROM order_items WHERE order_id = p_order_id AND unit_price > 0) THEN
            RAISE EXCEPTION 'Платный заказ подтверждается через регистрацию платежа';
        END IF;
    ELSIF p_status = 'shipped' AND order_status = 'paid' THEN
        IF NOT EXISTS (SELECT 1 FROM order_items WHERE order_id = p_order_id)
           OR EXISTS (SELECT 1 FROM order_items WHERE order_id = p_order_id AND warehouse_id IS NULL) THEN
            RAISE EXCEPTION 'Для отправки все позиции должны быть привязаны к складу';
        END IF;
    ELSIF p_status IS DISTINCT FROM 'delivered' OR order_status <> 'shipped' THEN
        RAISE EXCEPTION 'Недопустимый переход заказа из % в %', order_status, p_status;
    END IF;

    SELECT greatest(clock_timestamp(), max(changed_at) + interval '1 microsecond')
    INTO event_time FROM order_status_history WHERE order_id = p_order_id;

    IF p_status IN ('shipped', 'cancelled') THEN
        FOR stock_item IN
            SELECT warehouse_id, product_id, quantity FROM order_items
            WHERE order_id = p_order_id AND warehouse_id IS NOT NULL
            ORDER BY warehouse_id, product_id
        LOOP
            UPDATE product_stock
            SET reserved_quantity = reserved_quantity - stock_item.quantity,
                available_quantity = available_quantity
                    + CASE WHEN p_status = 'cancelled' THEN stock_item.quantity ELSE 0 END,
                updated_at = clock_timestamp()
            WHERE warehouse_id = stock_item.warehouse_id AND product_id = stock_item.product_id
              AND reserved_quantity >= stock_item.quantity;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'Нарушена целостность резерва заказа %', p_order_id;
            END IF;
            shipping_warehouse := stock_item.warehouse_id;
        END LOOP;
    END IF;

    IF p_status = 'shipped' THEN
        INSERT INTO shipments (order_id, warehouse_id, tracking_number, carrier, status, shipped_at)
        VALUES (p_order_id, shipping_warehouse, p_tracking_number, p_carrier, 'shipped', event_time);
    ELSIF p_status = 'delivered' THEN
        UPDATE shipments
        SET status = 'delivered', delivered_at = greatest(shipped_at, event_time)
        WHERE order_id = p_order_id AND status = 'shipped';
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Для заказа % не найдено отправление в пути', p_order_id;
        END IF;
    END IF;

    UPDATE orders SET status = p_status, version = version + 1 WHERE id = p_order_id;
    INSERT INTO order_status_history (order_id, status, changed_at, changed_by_employee_id)
    VALUES (p_order_id, p_status, event_time, p_employee_id);
END;
$$;

-- У остатка составной ключ, поэтому его нельзя представить одним record_id.
ALTER TABLE audit_log
    ALTER COLUMN record_id DROP NOT NULL,
    ADD COLUMN record_key JSONB;

CREATE FUNCTION audit_order_change() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    before_row JSONB;
    after_row JSONB;
    audited_row JSONB;
    audited_key JSONB;
    actor_id BIGINT;
BEGIN
    IF TG_OP <> 'INSERT' THEN
        before_row := to_jsonb(OLD);
    END IF;
    IF TG_OP <> 'DELETE' THEN
        after_row := to_jsonb(NEW);
    END IF;
    IF before_row = after_row THEN
        RETURN NULL;
    END IF;

    audited_row := coalesce(after_row, before_row);
    IF TG_TABLE_NAME = 'product_stock' THEN
        audited_key := jsonb_build_object(
            'warehouse_id', audited_row -> 'warehouse_id',
            'product_id', audited_row -> 'product_id'
        );
    ELSE
        audited_key := jsonb_build_object('id', audited_row -> 'id');
    END IF;

    actor_id := CASE TG_TABLE_NAME
        WHEN 'orders' THEN CASE WHEN TG_OP = 'INSERT' THEN (audited_row ->> 'created_by_employee_id')::BIGINT END
        WHEN 'payments' THEN (audited_row ->> 'confirmed_by_employee_id')::BIGINT
        WHEN 'order_status_history' THEN (audited_row ->> 'changed_by_employee_id')::BIGINT
    END;

    INSERT INTO audit_log (table_name, record_id, record_key, operation, changed_by_employee_id, old_data, new_data)
    VALUES (TG_TABLE_NAME, (audited_row ->> 'id')::BIGINT, audited_key, TG_OP, actor_id, before_row, after_row);
    RETURN NULL;
END;
$$;

CREATE TRIGGER audit_orders AFTER INSERT OR UPDATE OR DELETE ON orders
FOR EACH ROW EXECUTE FUNCTION audit_order_change();
CREATE TRIGGER audit_order_items AFTER INSERT OR UPDATE OR DELETE ON order_items
FOR EACH ROW EXECUTE FUNCTION audit_order_change();
CREATE TRIGGER audit_payments AFTER INSERT OR UPDATE OR DELETE ON payments
FOR EACH ROW EXECUTE FUNCTION audit_order_change();
CREATE TRIGGER audit_order_status_history AFTER INSERT OR UPDATE OR DELETE ON order_status_history
FOR EACH ROW EXECUTE FUNCTION audit_order_change();
CREATE TRIGGER audit_product_stock AFTER INSERT OR UPDATE OR DELETE ON product_stock
FOR EACH ROW EXECUTE FUNCTION audit_order_change();
CREATE TRIGGER audit_shipments AFTER INSERT OR UPDATE OR DELETE ON shipments
FOR EACH ROW EXECUTE FUNCTION audit_order_change();

COMMIT;
