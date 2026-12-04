BEGIN;

CREATE FUNCTION choose_order_warehouse(
    p_product_ids BIGINT[],
    p_quantities INTEGER[],
    p_required_warehouse BIGINT DEFAULT NULL
) RETURNS BIGINT
LANGUAGE plpgsql AS $$
DECLARE
    candidate_id BIGINT;
BEGIN
    IF coalesce(cardinality(p_product_ids), 0) = 0
       OR cardinality(p_product_ids) IS DISTINCT FROM cardinality(p_quantities)
       OR EXISTS (
           SELECT 1 FROM unnest(p_product_ids, p_quantities) AS item(product_id, quantity)
           WHERE product_id IS NULL OR quantity IS NULL OR quantity <= 0
       )
       OR (SELECT count(DISTINCT id) FROM unnest(p_product_ids) AS product(id)) <> cardinality(p_product_ids)
    THEN
        RAISE EXCEPTION 'Для выбора склада нужны уникальные товары с положительным количеством';
    END IF;

    FOR candidate_id IN
        SELECT warehouse.id
        FROM warehouses AS warehouse
        WHERE warehouse.is_active
          AND (p_required_warehouse IS NULL OR warehouse.id = p_required_warehouse)
          AND NOT EXISTS (
              SELECT 1 FROM unnest(p_product_ids, p_quantities) AS item(product_id, quantity)
              WHERE NOT EXISTS (
                  SELECT 1 FROM product_stock AS stock
                  JOIN products AS product ON product.id = stock.product_id AND product.is_active
                  WHERE stock.warehouse_id = warehouse.id AND stock.product_id = item.product_id
                    AND stock.available_quantity >= item.quantity
              )
          )
        ORDER BY warehouse.id
    LOOP
        -- Lock all required stock rows in the same order used for reservation and shipment.
        PERFORM stock.product_id
        FROM product_stock AS stock
        WHERE stock.warehouse_id = candidate_id AND stock.product_id = ANY(p_product_ids)
        ORDER BY stock.product_id
        FOR UPDATE;

        -- The preceding statement may have waited for a concurrent reservation.
        IF NOT EXISTS (
            SELECT 1 FROM unnest(p_product_ids, p_quantities) AS item(product_id, quantity)
            WHERE NOT EXISTS (
                SELECT 1 FROM product_stock AS stock
                WHERE stock.warehouse_id = candidate_id AND stock.product_id = item.product_id
                  AND stock.available_quantity >= item.quantity
            )
        ) THEN
            RETURN candidate_id;
        END IF;
    END LOOP;

    RAISE EXCEPTION 'Ни на одном подходящем складе не хватает товара для всего заказа';
END;
$$;

CREATE FUNCTION reserve_imported_order_items(p_order_id BIGINT) RETURNS VOID
LANGUAGE plpgsql AS $$
DECLARE
    product_ids BIGINT[];
    quantities INTEGER[];
    assigned_warehouse BIGINT;
    chosen_warehouse BIGINT;
BEGIN
    -- change_order_status already holds the order lock.
    SELECT array_agg(product_id ORDER BY product_id), array_agg(quantity ORDER BY product_id)
    INTO product_ids, quantities
    FROM order_items WHERE order_id = p_order_id AND warehouse_id IS NULL;
    IF product_ids IS NULL THEN
        RETURN;
    END IF;

    SELECT min(warehouse_id) INTO assigned_warehouse FROM order_items WHERE order_id = p_order_id;
    IF assigned_warehouse IS NOT NULL THEN
        -- A partially assigned order must lock its full stock set before reserving or shipping.
        PERFORM stock.product_id
        FROM product_stock AS stock
        JOIN order_items AS item ON item.product_id = stock.product_id AND item.order_id = p_order_id
        WHERE stock.warehouse_id = assigned_warehouse
        ORDER BY stock.product_id
        FOR UPDATE OF stock;
    END IF;
    chosen_warehouse := choose_order_warehouse(product_ids, quantities, assigned_warehouse);

    UPDATE product_stock AS stock
    SET available_quantity = stock.available_quantity - item.quantity,
        reserved_quantity = stock.reserved_quantity + item.quantity,
        updated_at = clock_timestamp()
    FROM order_items AS item
    WHERE item.order_id = p_order_id AND item.warehouse_id IS NULL
      AND stock.warehouse_id = chosen_warehouse AND stock.product_id = item.product_id;

    UPDATE order_items SET warehouse_id = chosen_warehouse
    WHERE order_id = p_order_id AND warehouse_id IS NULL;
END;
$$;

CREATE OR REPLACE FUNCTION change_order_status(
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
        IF NOT EXISTS (SELECT 1 FROM order_items WHERE order_id = p_order_id) THEN
            RAISE EXCEPTION 'Нельзя отправить заказ без позиций';
        END IF;
        IF (SELECT count(DISTINCT warehouse_id) FROM order_items WHERE order_id = p_order_id) > 1 THEN
            RAISE EXCEPTION 'В одном отправлении могут быть позиции только с одного склада';
        END IF;
        PERFORM reserve_imported_order_items(p_order_id);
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

COMMIT;
