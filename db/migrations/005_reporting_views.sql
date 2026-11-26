BEGIN;

CREATE VIEW order_line_details AS
SELECT item.id AS order_item_id, orders.id AS order_id, orders.ordered_at,
       orders.status AS order_status, customer.id AS customer_id,
       customer.full_name AS customer_name, category.id AS category_id,
       category.name AS category_name, product.id AS product_id,
       product.name AS product_name, product.sku,
       item.warehouse_id, warehouse.name AS warehouse_name,
       item.quantity, item.unit_price, item.quantity * item.unit_price AS line_total
FROM order_items AS item
JOIN orders ON orders.id = item.order_id
JOIN customers AS customer ON customer.id = orders.customer_id
JOIN products AS product ON product.id = item.product_id
JOIN categories AS category ON category.id = product.category_id
LEFT JOIN warehouses AS warehouse ON warehouse.id = item.warehouse_id;

CREATE VIEW order_summary AS
WITH item_totals AS (
    SELECT order_id, count(*) AS line_count, sum(quantity) AS units,
           sum(quantity * unit_price) AS order_total
    FROM order_items
    GROUP BY order_id
),
payment_totals AS (
    SELECT order_id, count(*) AS payment_count, sum(amount) AS paid_total
    FROM payments
    GROUP BY order_id
)
SELECT orders.id AS order_id, orders.customer_id, customer.full_name AS customer_name,
       orders.ordered_at, orders.status, orders.delivery_address,
       coalesce(item_totals.line_count, 0) AS line_count,
       coalesce(item_totals.units, 0) AS units,
       coalesce(item_totals.order_total, 0) AS order_total,
       coalesce(payment_totals.payment_count, 0) AS payment_count,
       coalesce(payment_totals.paid_total, 0) AS paid_total,
       CASE WHEN orders.status = 'cancelled' THEN 0
            ELSE greatest(coalesce(item_totals.order_total, 0)
                          - coalesce(payment_totals.paid_total, 0), 0)
       END AS amount_due,
       shipment.status AS shipment_status, shipment.warehouse_id AS shipping_warehouse_id,
       shipment.tracking_number, shipment.carrier, shipment.shipped_at, shipment.delivered_at
FROM orders
JOIN customers AS customer ON customer.id = orders.customer_id
LEFT JOIN item_totals ON item_totals.order_id = orders.id
LEFT JOIN payment_totals ON payment_totals.order_id = orders.id
LEFT JOIN shipments AS shipment ON shipment.order_id = orders.id;

CREATE VIEW outstanding_orders AS
SELECT order_id, customer_id, customer_name, ordered_at, status, order_total, paid_total, amount_due
FROM order_summary
WHERE amount_due > 0;

CREATE VIEW warehouse_inventory AS
SELECT warehouse.id AS warehouse_id, warehouse.name AS warehouse_name,
       warehouse.is_active AS warehouse_is_active,
       product.id AS product_id, product.sku, product.name AS product_name,
       product.is_active AS product_is_active, stock.available_quantity,
       stock.reserved_quantity, stock.updated_at
FROM product_stock AS stock
JOIN warehouses AS warehouse ON warehouse.id = stock.warehouse_id
JOIN products AS product ON product.id = stock.product_id;

CREATE VIEW monthly_category_sales AS
SELECT date_trunc('month', ordered_at AT TIME ZONE 'Europe/Moscow')::date AS month_start,
       category_id, category_name, count(DISTINCT order_id) AS order_count,
       sum(quantity) AS units, sum(line_total) AS ordered_amount,
       max(unit_price) AS max_unit_price
FROM order_line_details
WHERE order_status <> 'cancelled'
GROUP BY 1, category_id, category_name;

COMMIT;
