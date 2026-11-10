BEGIN;

CREATE TABLE customers (
    id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name       VARCHAR(100) NOT NULL,
    email           VARCHAR(255) NOT NULL UNIQUE,
    phone           VARCHAR(20),
    registered_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE employees (
    id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name       VARCHAR(100) NOT NULL,
    email           VARCHAR(255) NOT NULL UNIQUE,
    role            VARCHAR(30) NOT NULL,
    is_active       BOOLEAN NOT NULL DEFAULT TRUE,
    CONSTRAINT chk_employees_role CHECK (role IN ('manager', 'warehouse', 'admin'))
);

CREATE TABLE categories (
    id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name            VARCHAR(100) NOT NULL UNIQUE
);

CREATE TABLE products (
    id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    category_id     BIGINT NOT NULL REFERENCES categories (id) ON DELETE RESTRICT,
    name            VARCHAR(200) NOT NULL,
    sku             VARCHAR(50) NOT NULL UNIQUE,
    price           NUMERIC(10, 2) NOT NULL,
    is_active       BOOLEAN NOT NULL DEFAULT TRUE,
    CONSTRAINT chk_products_price CHECK (price >= 0)
);

CREATE TABLE warehouses (
    id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name            VARCHAR(100) NOT NULL UNIQUE,
    address         VARCHAR(300) NOT NULL,
    is_active       BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE product_stock (
    warehouse_id        BIGINT NOT NULL REFERENCES warehouses (id) ON DELETE RESTRICT,
    product_id          BIGINT NOT NULL REFERENCES products (id) ON DELETE RESTRICT,
    available_quantity  INTEGER NOT NULL DEFAULT 0,
    reserved_quantity   INTEGER NOT NULL DEFAULT 0,
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (warehouse_id, product_id),
    CONSTRAINT chk_product_stock_available CHECK (available_quantity >= 0),
    CONSTRAINT chk_product_stock_reserved CHECK (reserved_quantity >= 0)
);

CREATE TABLE orders (
    id                      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id             BIGINT NOT NULL REFERENCES customers (id) ON DELETE RESTRICT,
    created_by_employee_id  BIGINT REFERENCES employees (id) ON DELETE RESTRICT,
    ordered_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
    status                  VARCHAR(20) NOT NULL DEFAULT 'new',
    delivery_address        VARCHAR(300) NOT NULL,
    version                 INTEGER NOT NULL DEFAULT 1,
    CONSTRAINT chk_orders_status CHECK (status IN ('new', 'paid', 'shipped', 'delivered', 'cancelled')),
    CONSTRAINT chk_orders_version CHECK (version > 0)
);

CREATE TABLE order_items (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id    BIGINT NOT NULL REFERENCES orders (id) ON DELETE CASCADE,
    product_id  BIGINT NOT NULL REFERENCES products (id) ON DELETE RESTRICT,
    quantity    INTEGER NOT NULL,
    unit_price  NUMERIC(10, 2) NOT NULL,
    UNIQUE (order_id, product_id),
    CONSTRAINT chk_order_items_quantity CHECK (quantity > 0),
    CONSTRAINT chk_order_items_unit_price CHECK (unit_price >= 0)
);

CREATE TABLE payments (
    id                          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id                    BIGINT NOT NULL REFERENCES orders (id) ON DELETE RESTRICT,
    amount                      NUMERIC(10, 2) NOT NULL,
    method                      VARCHAR(20) NOT NULL,
    paid_at                     TIMESTAMPTZ NOT NULL DEFAULT now(),
    confirmed_by_employee_id    BIGINT REFERENCES employees (id) ON DELETE RESTRICT,
    CONSTRAINT chk_payments_amount CHECK (amount > 0),
    CONSTRAINT chk_payments_method CHECK (method IN ('card', 'cash', 'transfer'))
);

CREATE TABLE order_status_history (
    id                      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id                BIGINT NOT NULL REFERENCES orders (id) ON DELETE CASCADE,
    changed_by_employee_id  BIGINT REFERENCES employees (id) ON DELETE RESTRICT,
    status                  VARCHAR(20) NOT NULL,
    changed_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
    comment                 TEXT,
    CONSTRAINT chk_order_status_history_status CHECK (status IN ('new', 'paid', 'shipped', 'delivered', 'cancelled')),
    UNIQUE (order_id, changed_at)
);

CREATE TABLE shipments (
    id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id        BIGINT NOT NULL UNIQUE REFERENCES orders (id) ON DELETE RESTRICT,
    warehouse_id    BIGINT NOT NULL REFERENCES warehouses (id) ON DELETE RESTRICT,
    tracking_number VARCHAR(100) NOT NULL UNIQUE,
    carrier         VARCHAR(100) NOT NULL,
    status          VARCHAR(20) NOT NULL DEFAULT 'created',
    shipped_at      TIMESTAMPTZ,
    delivered_at    TIMESTAMPTZ,
    CONSTRAINT chk_shipments_status CHECK (status IN ('created', 'shipped', 'delivered', 'cancelled')),
    CONSTRAINT chk_shipments_dates CHECK (delivered_at IS NULL OR shipped_at IS NULL OR delivered_at >= shipped_at)
);

CREATE TABLE audit_log (
    id                      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name              VARCHAR(100) NOT NULL,
    record_id               BIGINT NOT NULL,
    operation               VARCHAR(10) NOT NULL,
    changed_by_employee_id  BIGINT REFERENCES employees (id) ON DELETE SET NULL,
    changed_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
    old_data                JSONB,
    new_data                JSONB,
    CONSTRAINT chk_audit_operation CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE'))
);

CREATE INDEX idx_orders_customer_id ON orders (customer_id);
CREATE INDEX idx_orders_status_ordered_at ON orders (status, ordered_at);
CREATE INDEX idx_order_items_product_id ON order_items (product_id);
CREATE INDEX idx_payments_order_id ON payments (order_id);
CREATE INDEX idx_order_status_history_order_changed_at ON order_status_history (order_id, changed_at DESC);
CREATE INDEX idx_audit_log_table_record ON audit_log (table_name, record_id, changed_at DESC);

COMMIT;
