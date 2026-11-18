BEGIN;

-- Исторические позиции загружены без информации об исходном складе.
ALTER TABLE order_items
    ADD COLUMN warehouse_id BIGINT;

-- Позиция с указанным складом должна ссылаться на существующий остаток
-- именно этого товара на этом складе.
ALTER TABLE order_items
    ADD CONSTRAINT fk_order_items_product_stock
    FOREIGN KEY (warehouse_id, product_id)
    REFERENCES product_stock (warehouse_id, product_id)
    ON DELETE RESTRICT;

CREATE INDEX idx_order_items_warehouse_product
    ON order_items (warehouse_id, product_id);

COMMIT;
