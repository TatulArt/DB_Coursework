BEGIN;

ALTER TABLE order_items
    ADD COLUMN warehouse_id BIGINT;

ALTER TABLE order_items
    ADD CONSTRAINT fk_order_items_product_stock
    FOREIGN KEY (warehouse_id, product_id)
    REFERENCES product_stock (warehouse_id, product_id)
    ON DELETE RESTRICT;

CREATE INDEX idx_order_items_warehouse_product
    ON order_items (warehouse_id, product_id);

COMMIT;
