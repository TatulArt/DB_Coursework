\if :{?ref_date}
\else
    \set ref_date 2026-11-02
\endif
\if :{?date_from}
\else
    \set date_from 2026-08-01
\endif
\if :{?date_to}
\else
    \set date_to 2026-12-01
\endif

SET TIME ZONE 'Europe/Moscow';

\echo '2.1а. Позиции неотменённых заказов за период'
SELECT order_id, ordered_at::date AS order_date, order_status, customer_name,
       category_name, product_name, warehouse_name, quantity, unit_price, line_total
FROM order_line_details
WHERE order_status <> 'cancelled'
  AND ordered_at >= :'date_from'::date
  AND ordered_at < :'date_to'::date
ORDER BY order_id, order_item_id;

\echo '2.1б. Пустые категории и товары, которых не было в заказах'
WITH stock_by_product AS (
    SELECT product_id,
           sum(available_quantity) FILTER (WHERE warehouse_is_active) AS available_quantity
    FROM warehouse_inventory
    GROUP BY product_id
)
SELECT category.name AS category_name, product.name AS product_name,
       CASE WHEN product.id IS NOT NULL THEN coalesce(stock.available_quantity, 0) END AS available_quantity,
       product.price
FROM categories AS category
LEFT JOIN products AS product ON product.category_id = category.id
LEFT JOIN stock_by_product AS stock ON stock.product_id = product.id
LEFT JOIN order_items AS item ON item.product_id = product.id
WHERE item.id IS NULL
ORDER BY category.name, product.name;

\echo '2.1в. Позиции электроники от 10000 в доставленных заказах хотя бы с одним карточным платежом'
SELECT order_id, customer_name, product_name, line_total
FROM order_line_details AS line
WHERE category_name = 'Электроника'
  AND order_status = 'delivered'
  AND line_total >= 10000
  AND EXISTS (
      SELECT 1 FROM payments
      WHERE order_id = line.order_id AND method = 'card'
  )
ORDER BY line_total DESC, order_id, order_item_id;

\echo '2.2а. Показатели по статусам заказов'
SELECT status, count(*) AS orders, count(DISTINCT customer_id) AS customers,
       sum(units) AS units, sum(order_total) AS ordered_amount,
       sum(paid_total) AS paid_amount, sum(amount_due) AS amount_due,
       round(avg(order_total), 2) AS avg_order
FROM order_summary
GROUP BY status
ORDER BY ordered_amount DESC, status;

\echo '2.2б. Клиенты с двумя заказами и стоимостью заказов выше 20000'
SELECT customer_id, customer_name, count(*) AS orders,
       sum(order_total) AS ordered_amount, round(avg(order_total), 2) AS avg_order,
       min(ordered_at)::date AS first_order, max(ordered_at)::date AS last_order
FROM order_summary
WHERE status <> 'cancelled' AND line_count > 0
GROUP BY customer_id, customer_name
HAVING sum(order_total) > 20000 AND count(*) >= 2
ORDER BY ordered_amount DESC, customer_id;

\echo '2.2в. Продажи по категориям и месяцам'
SELECT date_trunc('month', ordered_at)::date AS month_start, category_id, category_name,
       count(DISTINCT order_id) AS order_count, sum(quantity) AS units,
       sum(line_total) AS ordered_amount, max(unit_price) AS max_unit_price
FROM order_line_details
WHERE order_status <> 'cancelled'
  AND ordered_at >= :'date_from'::date
  AND ordered_at < :'date_to'::date
GROUP BY 1, category_id, category_name
ORDER BY month_start, ordered_amount DESC, category_id;

\echo '3.1. Товары дороже средней цены своей категории'
SELECT category.name AS category_name, product.name AS product_name,
       product.price, round(category_prices.avg_price, 2) AS category_avg
FROM products AS product
JOIN categories AS category ON category.id = product.category_id
JOIN (
    SELECT category_id, avg(price) AS avg_price FROM products GROUP BY category_id
) AS category_prices ON category_prices.category_id = category.id
WHERE product.price > category_prices.avg_price
ORDER BY category.name, product.price DESC, product.id;

\echo '3.2. Клиенты с карточным платежом от 20000'
SELECT customer.id, customer.full_name, customer.email
FROM customers AS customer
WHERE EXISTS (
    SELECT 1
    FROM orders JOIN payments ON payments.order_id = orders.id
    WHERE orders.customer_id = customer.id AND payments.method = 'card' AND payments.amount >= 20000
)
ORDER BY customer.id;

\echo '3.3. Клиенты с заказами до последних 30 календарных дней и без заказов в этом окне'
SELECT customer.id, customer.full_name, customer.email
FROM customers AS customer
WHERE EXISTS (
    SELECT 1 FROM orders
    WHERE customer_id = customer.id AND status <> 'cancelled'
      AND ordered_at < :'ref_date'::date - 29
)
AND NOT EXISTS (
    SELECT 1 FROM orders
    WHERE customer_id = customer.id AND status <> 'cancelled'
      AND ordered_at >= :'ref_date'::date - 29
      AND ordered_at < :'ref_date'::date + 1
)
ORDER BY customer.id;

\echo '3.4. Дата последнего заказа и сумма заказов каждого клиента'
SELECT customer.id, customer.full_name,
       (SELECT max(ordered_at)::date FROM orders
        WHERE customer_id = customer.id AND status <> 'cancelled') AS last_order,
       (SELECT coalesce(sum(order_total), 0) FROM order_summary
        WHERE customer_id = customer.id AND status <> 'cancelled') AS ordered_amount
FROM customers AS customer
ORDER BY ordered_amount DESC, customer.id;

\echo '4. Сегменты клиентов по стоимости заказов и активности'
WITH customer_stats AS (
    SELECT customer.id, customer.full_name, count(summary.order_id) AS orders,
           coalesce(sum(summary.order_total), 0) AS ordered_amount,
           max(summary.ordered_at) AS last_order
    FROM customers AS customer
    LEFT JOIN order_summary AS summary
           ON summary.customer_id = customer.id AND summary.status <> 'cancelled'
          AND summary.line_count > 0 AND summary.ordered_at < :'ref_date'::date + 1
    GROUP BY customer.id, customer.full_name
),
segments AS (
    SELECT customer_stats.*,
           CASE WHEN orders = 0 THEN 'Без заказов'
                WHEN ordered_amount >= 50000 THEN 'VIP'
                WHEN last_order < :'ref_date'::date - 29 THEN 'Спящие'
                ELSE 'Активные'
           END AS segment
    FROM customer_stats
),
segment_stats AS (
    SELECT segment, count(*) AS customers, sum(orders) AS orders,
           sum(ordered_amount) AS ordered_amount,
           string_agg(full_name, ', ' ORDER BY ordered_amount DESC, full_name, id) AS members
    FROM segments
    GROUP BY segment
)
SELECT segment, customers, orders, ordered_amount,
       round(100 * ordered_amount / nullif(sum(ordered_amount) OVER (), 0), 1) AS share_pct,
       members
FROM segment_stats
ORDER BY ordered_amount DESC, segment;

\echo 'Заказы с остатком к оплате'
SELECT * FROM outstanding_orders ORDER BY amount_due DESC, order_id;

\echo 'Остатки и резервы по складам'
SELECT * FROM warehouse_inventory ORDER BY warehouse_id, sku;
