from datetime import datetime
from decimal import Decimal
from zoneinfo import ZoneInfo

import streamlit as st

from app.ui.api_client import ApiError, request

PAGE_SIZE = 20
STATUS_LABELS = {
    "new": "Новый",
    "paid": "Оплачен",
    "shipped": "Отправлен в доставку",
    "delivered": "Доставлен",
    "cancelled": "Отменён",
}
PAYMENT_LABELS = {"card": "Карта", "cash": "Наличные", "transfer": "Перевод"}
MOSCOW = ZoneInfo("Europe/Moscow")


def money(value):
    return f"{Decimal(value):,.2f}".replace(",", " ").replace(".", ",") + " ₽"


def local_time(value):
    return datetime.fromisoformat(value).astimezone(MOSCOW).strftime("%d.%m.%Y %H:%M")


def selection(label, rows, key_field, label_field, *, widget_key):
    labels = {row[key_field]: row[label_field] for row in rows}
    return st.selectbox(label, list(labels), format_func=labels.__getitem__, key=widget_key)


def show_catalog():
    st.header("Каталог")
    categories = [{"id": None, "name": "Все категории"}, *request("GET", "/categories")]
    category_id = selection("Категория", categories, "id", "name", widget_key="catalog_category")
    page = st.number_input("Страница каталога", min_value=1, value=1, step=1,
                           key=f"catalog_page_{category_id}")
    params = {"limit": PAGE_SIZE, "offset": (page - 1) * PAGE_SIZE}
    if category_id is not None:
        params["category_id"] = category_id
    products = request("GET", "/products", params=params)
    if not products:
        st.info("На этой странице нет товаров.")
        return

    st.dataframe(
        [{"Товар": product["name"], "Артикул": product["sku"],
          "Цена": money(product["price"]), "Доступно": product["available_quantity"]}
         for product in products],
        hide_index=True,
    )
    product_id = selection("Товар", products, "id", "name", widget_key="catalog_product")
    product = request("GET", f"/products/{product_id}")
    stock = product["stock"]
    if stock:
        st.dataframe([{"Склад": row["warehouse_name"], "Доступно": row["available_quantity"]}
                      for row in stock], hide_index=True)
    available = max((row["available_quantity"] for row in stock), default=0)
    if available == 0:
        st.info("Сейчас товар недоступен.")
        return

    cart = st.session_state.cart
    current_quantity = cart.get(product_id, {}).get("quantity", 1)
    with st.form(key=f"cart_item_{product_id}"):
        quantity = st.number_input("Количество в корзине", min_value=1, max_value=available,
                                   value=min(current_quantity, available), step=1)
        if st.form_submit_button("Сохранить в корзине"):
            cart[product_id] = {"name": product["name"], "quantity": quantity}
            st.success("Товар сохранён в корзине. Оформление доступно на странице «Мои заказы».")


def show_checkout(token):
    cart = st.session_state.cart
    with st.expander("Оформить заказ", expanded=bool(cart)):
        if not cart:
            st.info("Добавьте товары на странице «Каталог».")
            return
        st.table([{"Товар": item["name"], "Количество": item["quantity"]} for item in cart.values()])
        remove_id = st.selectbox("Товар для удаления", list(cart),
                                 format_func=lambda product_id: cart[product_id]["name"])
        if st.button("Удалить из корзины"):
            del cart[remove_id]
            st.rerun()

        with st.form("checkout"):
            address = st.text_input("Адрес доставки", max_chars=300)
            submitted = st.form_submit_button("Создать заказ")
        if submitted:
            order = request("POST", "/orders", token=token, payload={
                "delivery_address": address,
                "items": [{"product_id": product_id, "quantity": item["quantity"]}
                          for product_id, item in cart.items()],
            })
            cart.clear()
            st.session_state.order_notice = f"Создан заказ № {order['order_id']}."
            st.session_state.recent_order = order["order_id"]
            st.session_state.open_recent_order = True
            st.rerun()


def apply_order_action(order_id, action, message, token, notice_key, payload=None):
    request("POST", f"/orders/{order_id}/{action}", payload=payload, token=token)
    st.session_state[notice_key] = message
    st.rerun()


def show_actions(order, token, *, admin):
    notice_key = "admin_notice" if admin else "order_notice"
    order_id = order["order_id"]
    status = order["status"]
    if status == "new":
        if Decimal(order["amount_due"]) > 0:
            with st.form(f"payment_{order_id}"):
                amount = st.text_input("Сумма платежа", value=order["amount_due"],
                                       key=f"payment_amount_{order_id}_{order['payment_count']}")
                method = st.selectbox("Способ оплаты", list(PAYMENT_LABELS),
                                      format_func=PAYMENT_LABELS.__getitem__)
                pay = st.form_submit_button("Зарегистрировать платёж")
            if pay:
                apply_order_action(order_id, "payments", "Платёж зарегистрирован.", token, notice_key,
                                   {"amount": amount.strip().replace(",", "."), "method": method})
        if order["payment_count"] == 0 and st.button("Отменить заказ", key=f"cancel_{order_id}"):
            apply_order_action(order_id, "cancel", "Заказ отменён.", token, notice_key)
    elif status == "paid":
        with st.form(f"shipping_{order_id}"):
            tracking = st.text_input("Номер отслеживания", value=f"DEMO-{order_id}", max_chars=100)
            carrier = st.text_input("Перевозчик", value="Учебная доставка", max_chars=100)
            ship = st.form_submit_button("Отправить")
        if ship:
            apply_order_action(order_id, "ship", "Отправление зарегистрировано.", token, notice_key,
                               {"tracking_number": tracking, "carrier": carrier})
    elif status == "shipped" and st.button("Доставить", key=f"deliver_{order_id}"):
        apply_order_action(order_id, "deliver", "Доставка подтверждена.", token, notice_key)


def show_order(order_id, token, *, admin):
    order = request("GET", f"/orders/{order_id}", token=token)
    st.subheader(f"Заказ № {order_id}")
    st.write(f"{STATUS_LABELS[order['status']]} · {order['customer_name']} · {local_time(order['ordered_at'])}")
    st.write(order["delivery_address"])
    total, paid, due = st.columns(3)
    total.metric("Стоимость", money(order["order_total"]))
    paid.metric("Оплачено", money(order["paid_total"]))
    due.metric("К оплате", money(order["amount_due"]))
    if order["tracking_number"]:
        st.text(f"Перевозчик: {order['carrier']}")
        st.text(f"Номер отслеживания: {order['tracking_number']}")
    if order["shipped_at"]:
        st.text(f"Отправлено: {local_time(order['shipped_at'])}")
    if order["delivered_at"]:
        st.text(f"Доставлено: {local_time(order['delivered_at'])}")
    if order["items"]:
        st.dataframe([{"Товар": item["product_name"], "Склад": item["warehouse_name"] or "—",
                       "Количество": item["quantity"], "Цена": money(item["unit_price"]),
                       "Сумма": money(item["line_total"])} for item in order["items"]], hide_index=True)

    history = request("GET", f"/orders/{order_id}/history", token=token)
    with st.expander("История статусов", expanded=True):
        if history:
            st.table([{"Дата": local_time(event["changed_at"]), "Статус": STATUS_LABELS[event["status"]],
                       "Сотрудник": event["employee_name"] or "—", "Комментарий": event["comment"] or "—"}
                      for event in history])
        else:
            st.info("У заказа пока нет записей истории.")
    show_actions(order, token, admin=admin)


def show_customer_orders():
    st.header("Мои заказы")
    customer = st.session_state.get("customer_session")
    if customer is None:
        with st.form("customer_login", clear_on_submit=True):
            name = st.text_input("Имя и фамилия", max_chars=100)
            submitted = st.form_submit_button("Продолжить")
        if submitted:
            st.session_state.customer_session = request(
                "POST", "/sessions/customer", payload={"full_name": name},
            )
            st.rerun()
        return

    st.text(customer["full_name"])
    if st.button("Сменить покупателя"):
        for key in ("customer_session", "recent_order", "open_recent_order", "order_notice"):
            st.session_state.pop(key, None)
        st.session_state.cart.clear()
        st.rerun()

    token = customer["access_token"]
    try:
        show_checkout(token)
    except ApiError as error:
        st.error(str(error))
    show_orders(token, admin=False, widget_scope=f"customer_{customer['customer_id']}")


def admin_token():
    session = st.session_state.get("admin_session")
    if session is None:
        with st.form("admin_login", clear_on_submit=True):
            password = st.text_input("Пароль администратора", type="password")
            submitted = st.form_submit_button("Войти")
        if submitted:
            st.session_state.admin_session = request("POST", "/sessions/admin", payload={"password": password})
            st.rerun()
        return None

    if st.button("Выйти из аккаунта администратора"):
        st.session_state.pop("admin_session", None)
        st.session_state.pop("admin_notice", None)
        st.rerun()
    return session["access_token"]


def show_admin():
    st.header("Админ")
    token = admin_token()
    if token:
        st.link_button("Открыть редактор базы данных", "http://127.0.0.1:5050")
        show_orders(token, admin=True, widget_scope="admin")


def show_reports():
    st.header("Отчёты")
    token = admin_token()
    if not token:
        return

    report_title = st.radio("Отчёт", ("Продажи по месяцам", "Задолженность", "Остатки по складам"),
                            horizontal=True)
    filters = {}
    if report_title == "Продажи по месяцам":
        st.caption("Стоимость позиций неотменённых заказов, включая открытые заказы.")
        if st.button("Обновить отчёт о продажах"):
            request("POST", "/admin/reports/sales/refresh", token=token)
            st.success("Отчёт о продажах обновлён.")
        start, end = st.columns(2)
        first = start.date_input("С месяца", value=None, format="DD.MM.YYYY")
        last = end.date_input("По месяц включительно", value=None, format="DD.MM.YYYY")
        if first:
            filters["month_from"] = first.isoformat()
        if last:
            filters["month_to"] = last.isoformat()

    page = st.number_input("Страница отчёта", min_value=1, value=1, step=1,
                           key=f"report_page_{report_title}_{filters}")
    params = {**filters, "limit": PAGE_SIZE, "offset": (page - 1) * PAGE_SIZE}
    if report_title == "Продажи по месяцам":
        report = request("GET", "/admin/reports/sales", token=token, params=params)
        st.caption(f"Снимок обновлён {local_time(report['refreshed_at'])} (МСК)")
        rows = [
            {"Месяц": datetime.fromisoformat(row["month_start"]).strftime("%m.%Y"),
             "Категория": row["category_name"], "Заказов": row["order_count"], "Единиц": row["units"],
             "Стоимость позиций": money(row["ordered_amount"]),
             "Макс. цена за единицу": money(row["max_unit_price"])}
            for row in report["rows"]
        ]
    elif report_title == "Задолженность":
        report = request("GET", "/admin/reports/outstanding", token=token, params=params)
        rows = [
            {"Заказ": row["order_id"], "Покупатель": row["customer_name"],
             "Статус": STATUS_LABELS[row["status"]], "Дата": local_time(row["ordered_at"]),
             "Стоимость": money(row["order_total"]), "Оплачено": money(row["paid_total"]),
             "К оплате": money(row["amount_due"])}
            for row in report
        ]
    else:
        report = request("GET", "/admin/reports/inventory", token=token, params=params)
        rows = [
            {"Склад": row["warehouse_name"], "Товар": row["product_name"], "Артикул": row["sku"],
             "Доступно": row["available_quantity"], "В резерве": row["reserved_quantity"]}
            for row in report
        ]
    if rows:
        st.dataframe(rows, hide_index=True)
    else:
        st.info("На этой странице нет данных.")


def show_orders(token, *, admin, widget_scope):
    notice = st.session_state.pop("admin_notice" if admin else "order_notice", None)
    if notice:
        st.success(notice)
    order_status = st.selectbox("Фильтр по статусу", [None, *STATUS_LABELS],
                                format_func=lambda status: STATUS_LABELS.get(status, "Все статусы"),
                                key=f"{widget_scope}_order_filter")
    page = st.number_input("Страница заказов", min_value=1, value=1, step=1,
                           key=f"{widget_scope}_orders_page_{order_status}")
    params = {"limit": PAGE_SIZE, "offset": (page - 1) * PAGE_SIZE}
    if order_status is not None:
        params["status"] = order_status
    path = "/admin/orders" if admin else "/orders"
    orders = request("GET", path, params=params, token=token)
    if orders:
        st.dataframe([{"№": order["order_id"], "Покупатель": order["customer_name"],
                       "Статус": STATUS_LABELS[order["status"]], "Дата": local_time(order["ordered_at"]),
                       "Стоимость": money(order["order_total"])} for order in orders], hide_index=True)
    else:
        st.info("На этой странице нет заказов.")

    order_ids = [order["order_id"] for order in orders]
    recent = None if admin else st.session_state.get("recent_order")
    if not admin and st.session_state.pop("open_recent_order", False) and recent not in order_ids:
        order_ids.insert(0, recent)
    if order_ids:
        default_index = order_ids.index(recent) if recent in order_ids else 0
        order_id = st.selectbox("Номер заказа", order_ids, index=default_index,
                                key=f"{widget_scope}_order_{order_status}_{page}_{recent}")
        show_order(order_id, token, admin=admin)


def main():
    st.set_page_config(page_title="Интернет-магазин", layout="wide")
    if "cart" not in st.session_state:
        st.session_state.cart = {}
    page = st.sidebar.radio("Раздел", ("Каталог", "Мои заказы", "Админ", "Отчёты"))
    try:
        if page == "Каталог":
            show_catalog()
        elif page == "Мои заказы":
            show_customer_orders()
        elif page == "Админ":
            show_admin()
        else:
            show_reports()
    except ApiError as error:
        st.error(str(error))


main()
