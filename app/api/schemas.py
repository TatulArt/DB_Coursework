from datetime import date, datetime
from decimal import Decimal
from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, StringConstraints, model_validator

DatabaseId = Annotated[int, Field(gt=0, le=2**63 - 1)]
OrderStatus = Literal["new", "paid", "shipped", "delivered", "cancelled"]


class Category(BaseModel):
    id: DatabaseId
    name: str


class Product(BaseModel):
    id: DatabaseId
    category_id: DatabaseId
    name: str
    sku: str
    price: Decimal
    available_quantity: int


class WarehouseStock(BaseModel):
    warehouse_id: DatabaseId
    warehouse_name: str
    available_quantity: int


class ProductDetails(Product):
    stock: list[WarehouseStock]


class OrderItemInput(BaseModel):
    product_id: DatabaseId
    quantity: Annotated[int, Field(gt=0, le=2**31 - 1)]


class OrderInput(BaseModel):
    model_config = ConfigDict(extra="forbid")

    delivery_address: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=300)]
    items: Annotated[list[OrderItemInput], Field(min_length=1)]

    @model_validator(mode="after")
    def unique_products(self):
        if len({item.product_id for item in self.items}) != len(self.items):
            raise ValueError("Укажите каждый товар в заказе один раз")
        return self


class OrderSummary(BaseModel):
    order_id: DatabaseId
    customer_id: DatabaseId
    customer_name: str
    ordered_at: datetime
    status: OrderStatus
    delivery_address: str
    line_count: int
    units: int
    order_total: Decimal
    payment_count: int
    paid_total: Decimal
    amount_due: Decimal
    shipment_status: str | None
    shipping_warehouse_id: DatabaseId | None
    tracking_number: str | None
    carrier: str | None
    shipped_at: datetime | None
    delivered_at: datetime | None


class OrderLine(BaseModel):
    order_item_id: DatabaseId
    product_id: DatabaseId
    product_name: str
    sku: str
    warehouse_id: DatabaseId | None
    warehouse_name: str | None
    quantity: int
    unit_price: Decimal
    line_total: Decimal


class OrderDetails(OrderSummary):
    items: list[OrderLine]


class PaymentInput(BaseModel):
    amount: Annotated[Decimal, Field(gt=0, max_digits=10, decimal_places=2)]
    method: Literal["card", "cash", "transfer"]


class PaymentResult(BaseModel):
    payment_id: DatabaseId
    order: OrderSummary


ShipmentText = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100, pattern=r"^[^\x00]+$")
]


class ShipmentInput(BaseModel):
    tracking_number: ShipmentText
    carrier: ShipmentText


class OrderStatusEvent(BaseModel):
    status: OrderStatus
    changed_at: datetime
    employee_id: DatabaseId | None
    employee_name: str | None
    comment: str | None


class CustomerLogin(BaseModel):
    full_name: Annotated[str, StringConstraints(min_length=1, max_length=100, pattern=r"^[^\x00]+$")]


class CustomerSession(BaseModel):
    customer_id: DatabaseId
    full_name: str
    access_token: str


class AdminLogin(BaseModel):
    password: Annotated[str, Field(min_length=1, max_length=1024)]


class AdminToken(BaseModel):
    access_token: str


class SalesRow(BaseModel):
    month_start: date
    category_id: DatabaseId
    category_name: str
    order_count: int
    units: int
    ordered_amount: Decimal
    max_unit_price: Decimal


class SalesRefresh(BaseModel):
    refreshed_at: datetime


class SalesReport(SalesRefresh):
    rows: list[SalesRow]


class OutstandingOrder(BaseModel):
    order_id: DatabaseId
    customer_name: str
    ordered_at: datetime
    status: OrderStatus
    order_total: Decimal
    paid_total: Decimal
    amount_due: Decimal


class InventoryRow(WarehouseStock):
    product_id: DatabaseId
    product_name: str
    sku: str
    reserved_quantity: int
