BEGIN;

CREATE FUNCTION reserve_order_item(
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
    RETURN item_id;
END;
$$;

COMMIT;
