# Итоговая модель данных

## Общая структура

Модель сохраняет сущности лабораторных работ и расширяет их складом, сотрудниками и доставкой.

| Таблица | Назначение |
|---|---|
| `customers` | покупатели |
| `employees` | сотрудники магазина |
| `categories` | категории товаров |
| `products` | каталог товаров |
| `warehouses` | склады |
| `product_stock` | остатки товаров по складам |
| `orders` | заказы |
| `order_items` | состав заказов |
| `payments` | оплаты |
| `order_status_history` | история статусов заказов |
| `shipments` | доставка заказов |
| `audit_log` | аудит изменений |

## Сущности и ключи

### `customers`

- `id` — PK;
- `full_name` — обязательное имя;
- `email` — обязательный уникальный адрес;
- `phone` — необязательный телефон;
- `registered_at` — дата регистрации.

### `employees`

- `id` — PK;
- `full_name` — имя сотрудника;
- `email` — уникальный рабочий адрес;
- `role` — роль сотрудника;
- `is_active` — признак активности.

### `categories`

- `id` — PK;
- `name` — уникальное название.

### `products`

- `id` — PK;
- `category_id` — FK на `categories`;
- `name` — название товара;
- `sku` — уникальный артикул;
- `price` — текущая цена;
- `is_active` — доступность товара.

### `warehouses`

- `id` — PK;
- `name` — уникальное название;
- `address` — адрес склада;
- `is_active` — признак работы склада.

### `product_stock`

- `warehouse_id` — часть составного PK и FK на `warehouses`;
- `product_id` — часть составного PK и FK на `products`;
- `available_quantity` — доступный остаток;
- `reserved_quantity` — зарезервированный остаток;
- `updated_at` — время изменения остатка.

Ограничение запаса: `available_quantity >= 0`, `reserved_quantity >= 0`.

### `orders`

- `id` — PK;
- `customer_id` — FK на `customers`;
- `created_by_employee_id` — FK на `employees`, может быть `NULL`;
- `ordered_at` — время оформления;
- `status` — текущий статус;
- `delivery_address` — адрес доставки;
- `version` — версия строки для контроля конкурентных изменений.

### `order_items`

- `id` — PK;
- `order_id` — FK на `orders`;
- `product_id` — FK на `products`;
- `warehouse_id` — склад товара, для исторических позиций может быть `NULL`;
- `quantity` — количество товара;
- `unit_price` — цена на момент заказа.

Уникальность пары `(order_id, product_id)` сохраняется из лабораторной работы. Составной внешний ключ `(warehouse_id, product_id)` ссылается на остаток товара на выбранном складе. Для исторических позиций склад неизвестен.

### `payments`

- `id` — PK;
- `order_id` — FK на `orders`;
- `amount` — положительная сумма;
- `method` — способ оплаты;
- `paid_at` — время платежа;
- `confirmed_by_employee_id` — FK на `employees`, может быть `NULL`.

### `order_status_history`

- `id` — PK;
- `order_id` — FK на `orders`;
- `changed_by_employee_id` — FK на `employees`, может быть `NULL`;
- `status` — новый статус;
- `changed_at` — время изменения;
- `comment` — комментарий.

### `shipments`

- `id` — PK;
- `order_id` — уникальный FK на `orders`;
- `warehouse_id` — FK на `warehouses`;
- `tracking_number` — уникальный номер отправления;
- `carrier` — служба доставки;
- `status` — статус доставки;
- `shipped_at` — дата отправки;
- `delivered_at` — дата доставки.

### `audit_log`

- `id` — PK;
- `table_name` — измененная таблица;
- `record_id` — идентификатор измененной записи;
- `operation` — `INSERT`, `UPDATE` или `DELETE`;
- `changed_by_employee_id` — FK на `employees`, может быть `NULL`;
- `changed_at` — время изменения;
- `old_data` — прежнее состояние в `jsonb`;
- `new_data` — новое состояние в `jsonb`.

## Связи

- `customers` 1:N `orders`;
- `employees` 1:N `orders`;
- `employees` 1:N `payments`;
- `employees` 1:N `order_status_history`;
- `employees` 1:N `audit_log`;
- `categories` 1:N `products`;
- `products` M:N `warehouses` через `product_stock`;
- `orders` 1:N `order_items`;
- `products` 1:N `order_items`;
- `orders` 1:N `payments`;
- `orders` 1:N `order_status_history`;
- `orders` 1:0..1 `shipments`;
- `warehouses` 1:N `shipments`.

## Правила удаления

- категорию нельзя удалить, если в ней есть товары;
- товар нельзя удалить, если он встречается в заказах;
- покупателя нельзя удалить, если у него есть заказы;
- заказ нельзя удалить, если по нему есть платежи или отправление;
- удаление заказа без платежей допускается вместе с позициями и историей статусов;
- записи аудита не удаляются каскадно.

## Бизнес-ограничения для серверной логики

1. Количество товара в заказе должно быть положительным.
2. Оплата должна быть положительной и не должна превышать сумму заказа с учетом ранее подтвержденных платежей.
3. Нельзя оплатить отмененный заказ.
4. При добавлении позиции проверяется доступный остаток.
5. Резервирование товара изменяет остатки атомарно.
6. Для каждой смены статуса добавляется запись истории.
7. Статус заказа и последний статус в истории должны совпадать.
8. Дата доставки не может быть раньше даты отправки.
9. Аудит сохраняется для изменений заказов, оплат, остатков и статусов.
