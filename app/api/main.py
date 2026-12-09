import os
from datetime import date
from typing import Annotated
from uuid import uuid4

import psycopg
from fastapi import Depends, FastAPI, HTTPException, Query, Request
from fastapi.responses import JSONResponse
from psycopg.rows import dict_row

from .schemas import (
    AdminLogin, AdminToken, Category, CustomerLogin, CustomerSession, DatabaseId,
    OrderDetails, OrderInput, OrderStatus, OrderSummary,
    InventoryRow, OrderStatusEvent, OutstandingOrder, PaymentInput, PaymentResult,
    Product, ProductDetails, SalesRefresh, SalesReport, ShipmentInput,
)

from .sessions import ActiveSession, AdminSession, check_admin_password, issue_token

app = FastAPI(title="API интернет-магазина")


def database():
    connection_string = os.environ.get("DATABASE_URL")
    if not connection_string:
        raise HTTPException(503, "Подключение к базе данных не настроено")
    with psycopg.connect(connection_string, row_factory=dict_row, connect_timeout=5) as connection:
        yield connection


Database = Annotated[psycopg.Connection, Depends(database, scope="function")]
PageSize = Annotated[int, Query(ge=1, le=100)]
PageOffset = Annotated[int, Query(ge=0, le=2**63 - 1)]

PRODUCTS = """
    SELECT product.id, product.category_id, product.name, product.sku,
           product.price, coalesce(stock.available_quantity, 0) AS available_quantity
    FROM products AS product
    LEFT JOIN (
        SELECT product_id, sum(available_quantity) AS available_quantity
        FROM warehouse_inventory
        WHERE warehouse_is_active
        GROUP BY product_id
    ) AS stock ON stock.product_id = product.id
    WHERE product.is_active
"""


@app.exception_handler(psycopg.OperationalError)
def database_unavailable(request: Request, error: psycopg.OperationalError):
    return JSONResponse(status_code=503, content={"detail": "База данных временно недоступна"})


@app.get("/categories", response_model=list[Category])
def categories(connection: Database):
    return connection.execute("SELECT id, name FROM categories ORDER BY name, id").fetchall()


@app.get("/products", response_model=list[Product])
def products(connection: Database, category_id: DatabaseId | None = None,
             limit: PageSize = 50, offset: PageOffset = 0):
    query = PRODUCTS
    parameters = []
    if category_id is not None:
        query += " AND product.category_id = %s"
        parameters.append(category_id)
    return connection.execute(
        query + " ORDER BY product.id LIMIT %s OFFSET %s",
        [*parameters, limit, offset],
    ).fetchall()


@app.get("/products/{product_id}", response_model=ProductDetails)
def product(product_id: DatabaseId, connection: Database):
    connection.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
    data = connection.execute(PRODUCTS + " AND product.id = %s", (product_id,)).fetchone()
    if data is None:
        raise HTTPException(404, "Товар не найден")
    data["stock"] = connection.execute(
        """
        SELECT warehouse_id, warehouse_name, available_quantity
        FROM warehouse_inventory
        WHERE product_id = %s AND warehouse_is_active
        ORDER BY warehouse_id
        """,
        (product_id,),
    ).fetchall()
    return data


@app.post("/sessions/customer", response_model=CustomerSession)
def login_customer(login: CustomerLogin, connection: Database):
    full_name = " ".join(login.full_name.split())
    if not full_name:
        raise HTTPException(422, "Введите имя")
    # Serialize name lookups and creation in concurrent login requests.
    connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(lower(%s), 0))", (full_name,))
    matches = connection.execute(
        """
        SELECT id AS customer_id, full_name FROM customers
        WHERE lower(btrim(regexp_replace(full_name, '[[:space:]]+', ' ', 'g'))) = lower(%s)
        ORDER BY id
        LIMIT 2
        """,
        (full_name,),
    ).fetchall()
    if len(matches) > 1:
        raise HTTPException(409, "Найдено несколько покупателей с этим именем")
    if matches:
        customer = matches[0]
    else:
        customer = connection.execute(
            """
            INSERT INTO customers (full_name, email) VALUES (%s, %s)
            RETURNING id AS customer_id, full_name
            """,
            (full_name, f"{uuid4().hex}@customers.invalid"),
        ).fetchone()
    return {**customer, "access_token": issue_token(customer["customer_id"])}


@app.post("/sessions/admin", response_model=AdminToken)
def login_admin(login: AdminLogin):
    check_admin_password(login.password)
    return {"access_token": issue_token(None)}


def list_orders(connection: psycopg.Connection, customer_id: int | None,
                status: OrderStatus | None, limit: int, offset: int):
    filters = []
    parameters = []
    if customer_id is not None:
        filters.append("customer_id = %s")
        parameters.append(customer_id)
    if status is not None:
        filters.append("status = %s")
        parameters.append(status)
    query = "SELECT * FROM order_summary"
    if filters:
        query += " WHERE " + " AND ".join(filters)
    return connection.execute(
        query + " ORDER BY ordered_at DESC, order_id DESC LIMIT %s OFFSET %s",
        [*parameters, limit, offset],
    ).fetchall()


@app.get("/orders", response_model=list[OrderSummary])
def orders(session: ActiveSession, connection: Database, status: OrderStatus | None = None,
           limit: PageSize = 50, offset: PageOffset = 0):
    if session.customer_id is None:
        raise HTTPException(403, "Используйте раздел администратора")
    return list_orders(connection, session.customer_id, status, limit, offset)


@app.get("/admin/orders", response_model=list[OrderSummary])
def admin_orders(session: AdminSession, connection: Database, status: OrderStatus | None = None,
                 limit: PageSize = 50, offset: PageOffset = 0):
    return list_orders(connection, None, status, limit, offset)


def require_order(connection: psycopg.Connection, order_id: int, customer_id: int | None, *, lock=False):
    query = "SELECT id FROM orders WHERE id = %s"
    parameters = [order_id]
    if customer_id is not None:
        query += " AND customer_id = %s"
        parameters.append(customer_id)
    if lock:
        query += " FOR UPDATE"
    if connection.execute(query, parameters).fetchone() is None:
        raise HTTPException(404, "Заказ не найден")


def load_order_summary(connection: psycopg.Connection, order_id: int):
    data = connection.execute("SELECT * FROM order_summary WHERE order_id = %s", (order_id,)).fetchone()
    if data is None:
        raise HTTPException(404, "Заказ не найден")
    return data


def load_order(connection: psycopg.Connection, order_id: int):
    data = load_order_summary(connection, order_id)
    data["items"] = connection.execute(
        """
        SELECT order_item_id, product_id, product_name, sku, warehouse_id, warehouse_name,
               quantity, unit_price, line_total
        FROM order_line_details
        WHERE order_id = %s
        ORDER BY order_item_id
        """,
        (order_id,),
    ).fetchall()
    return data


@app.get("/orders/{order_id}", response_model=OrderDetails)
def order(order_id: DatabaseId, session: ActiveSession, connection: Database):
    connection.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
    require_order(connection, order_id, session.customer_id)
    return load_order(connection, order_id)


@app.post("/orders", response_model=OrderDetails, status_code=201)
def create_order(order_input: OrderInput, session: ActiveSession, connection: Database):
    if session.customer_id is None:
        raise HTTPException(403, "Для оформления войдите как покупатель")
    try:
        order_id = connection.execute(
            "SELECT create_order(%s, %s) AS order_id",
            (session.customer_id, order_input.delivery_address),
        ).fetchone()["order_id"]

        warehouse_id = connection.execute(
            "SELECT choose_order_warehouse(%s::bigint[], %s::integer[]) AS warehouse_id",
            ([item.product_id for item in order_input.items], [item.quantity for item in order_input.items]),
        ).fetchone()["warehouse_id"]

        # Use the same lock order as warehouse selection and shipment.
        for item in sorted(order_input.items, key=lambda line: line.product_id):
            connection.execute(
                "SELECT reserve_order_item(%s, %s, %s, %s)",
                (order_id, item.product_id, warehouse_id, item.quantity),
            )
    except psycopg.errors.ForeignKeyViolation as error:
        if error.diag.table_name != "orders":
            raise
        raise HTTPException(404, "Покупатель не найден") from error
    except psycopg.errors.RaiseException as error:
        raise HTTPException(409, error.diag.message_primary) from error
    return load_order(connection, order_id)


@app.post("/orders/{order_id}/payments", response_model=PaymentResult, status_code=201)
def record_payment(order_id: DatabaseId, payment: PaymentInput, session: ActiveSession, connection: Database):
    require_order(connection, order_id, session.customer_id, lock=True)
    try:
        row = connection.execute(
            "SELECT register_payment(%s, %s, %s) AS payment_id",
            (order_id, payment.amount, payment.method),
        ).fetchone()
    except psycopg.errors.RaiseException as error:
        raise HTTPException(409, error.diag.message_primary) from error
    return {"payment_id": row["payment_id"], "order": load_order_summary(connection, order_id)}


def transition(connection: psycopg.Connection, order_id: int, status: OrderStatus,
               customer_id: int | None, shipment: ShipmentInput | None = None):
    require_order(connection, order_id, customer_id, lock=True)
    try:
        connection.execute(
            "SELECT change_order_status(%s, %s, NULL, %s, %s)",
            (order_id, status, shipment.tracking_number if shipment else None,
             shipment.carrier if shipment else None),
        )
    except psycopg.errors.RaiseException as error:
        raise HTTPException(409, error.diag.message_primary) from error
    except psycopg.errors.UniqueViolation as error:
        if error.diag.constraint_name != "shipments_tracking_number_key":
            raise
        raise HTTPException(409, "Номер отслеживания уже используется") from error
    return load_order_summary(connection, order_id)


@app.post("/orders/{order_id}/cancel", response_model=OrderSummary)
def cancel_order(order_id: DatabaseId, session: ActiveSession, connection: Database):
    return transition(connection, order_id, "cancelled", session.customer_id)


@app.post("/orders/{order_id}/ship", response_model=OrderSummary)
def ship_order(order_id: DatabaseId, shipment: ShipmentInput, session: ActiveSession, connection: Database):
    return transition(connection, order_id, "shipped", session.customer_id, shipment)


@app.post("/orders/{order_id}/deliver", response_model=OrderSummary)
def deliver_order(order_id: DatabaseId, session: ActiveSession, connection: Database):
    return transition(connection, order_id, "delivered", session.customer_id)


@app.get("/orders/{order_id}/history", response_model=list[OrderStatusEvent])
def order_history(order_id: DatabaseId, session: ActiveSession, connection: Database):
    connection.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
    require_order(connection, order_id, session.customer_id)
    rows = connection.execute(
        """
        SELECT history.status, history.changed_at, history.changed_by_employee_id AS employee_id,
               employee.full_name AS employee_name, history.comment
        FROM orders
        LEFT JOIN order_status_history AS history ON history.order_id = orders.id
        LEFT JOIN employees AS employee ON employee.id = history.changed_by_employee_id
        WHERE orders.id = %s
        ORDER BY history.changed_at, history.id
        """,
        (order_id,),
    ).fetchall()
    if not rows:
        raise HTTPException(404, "Заказ не найден")
    return [row for row in rows if row["status"] is not None]


@app.get("/admin/reports/sales", response_model=SalesReport)
def report_sales(session: AdminSession, connection: Database, month_from: date | None = None,
                 month_to: date | None = None, limit: PageSize = 50, offset: PageOffset = 0):
    first_month = month_from.replace(day=1) if month_from else None
    last_month = month_to.replace(day=1) if month_to else None
    if first_month and last_month and first_month > last_month:
        raise HTTPException(422, "Начальный месяц должен быть не позже конечного")

    connection.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
    metadata = connection.execute("SELECT refreshed_at FROM monthly_sales_refresh_state").fetchone()
    rows = connection.execute(
        """
        SELECT month_start, category_id, category_name, order_count, units, ordered_amount, max_unit_price
        FROM monthly_category_sales_snapshot
        WHERE (%(first)s::date IS NULL OR month_start >= %(first)s::date)
          AND (%(last)s::date IS NULL OR month_start <= %(last)s::date)
        ORDER BY month_start DESC, ordered_amount DESC, category_id
        LIMIT %(limit)s OFFSET %(offset)s
        """,
        {"first": first_month, "last": last_month, "limit": limit, "offset": offset},
    ).fetchall()
    return {**metadata, "rows": rows}


@app.post("/admin/reports/sales/refresh", response_model=SalesRefresh)
def refresh_sales_report(session: AdminSession, connection: Database):
    return connection.execute("SELECT refresh_monthly_sales() AS refreshed_at").fetchone()


@app.get("/admin/reports/outstanding", response_model=list[OutstandingOrder])
def report_outstanding(session: AdminSession, connection: Database,
                       limit: PageSize = 50, offset: PageOffset = 0):
    return connection.execute(
        """
        SELECT order_id, customer_name, ordered_at, status, order_total, paid_total, amount_due
        FROM outstanding_orders
        ORDER BY amount_due DESC, order_id
        LIMIT %s OFFSET %s
        """,
        (limit, offset),
    ).fetchall()


@app.get("/admin/reports/inventory", response_model=list[InventoryRow])
def report_inventory(session: AdminSession, connection: Database, warehouse_id: DatabaseId | None = None,
                     limit: PageSize = 50, offset: PageOffset = 0):
    return connection.execute(
        """
        SELECT warehouse_id, warehouse_name, product_id, product_name, sku, available_quantity, reserved_quantity
        FROM warehouse_inventory
        WHERE (%(warehouse)s::bigint IS NULL OR warehouse_id = %(warehouse)s::bigint)
        ORDER BY warehouse_name, warehouse_id, sku
        LIMIT %(limit)s OFFSET %(offset)s
        """,
        {"warehouse": warehouse_id, "limit": limit, "offset": offset},
    ).fetchall()
