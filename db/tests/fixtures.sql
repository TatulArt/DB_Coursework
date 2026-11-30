INSERT INTO customers (full_name, email) VALUES ('Тестовый покупатель', 'workflow@test.example');
INSERT INTO categories (name) VALUES ('Тестовая категория');
INSERT INTO warehouses (name, address) VALUES ('Тестовый склад', 'Тестовый адрес');

INSERT INTO products (category_id, name, sku, price)
SELECT id, 'Тестовый товар', 'TEST-ITEM', 100
FROM categories WHERE name = 'Тестовая категория';

INSERT INTO product_stock (warehouse_id, product_id, available_quantity)
SELECT warehouse.id, product.id, 1
FROM warehouses AS warehouse
CROSS JOIN products AS product
WHERE warehouse.name = 'Тестовый склад' AND product.sku = 'TEST-ITEM';
