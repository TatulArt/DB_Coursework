"""Run the PostgreSQL workflow tests in a disposable database."""

from pathlib import Path
import subprocess
import tempfile
import time
from uuid import uuid4

DB_NAME = f"coursework_test_{uuid4().hex}"
DB_DIRECTORY = Path(__file__).resolve().parents[1]
PSQL = ["psql", "-X", "--no-password", "-v", "ON_ERROR_STOP=1"]
CUSTOMER = "(SELECT id FROM customers WHERE email = 'workflow@test.example')"
PRODUCT = "(SELECT id FROM products WHERE sku = 'TEST-ITEM')"


def run_psql(*arguments, database=DB_NAME):
    result = subprocess.run(
        [*PSQL, "-d", database, *arguments],
        capture_output=True, text=True, timeout=30,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.strip())
    return result.stdout.strip()


def scalar(query):
    return run_psql("-Atq", "-c", query)


def expect(query, expected):
    actual = scalar(query)
    if actual != expected:
        raise AssertionError(f"Expected {expected!r}, got {actual!r}\n{query}")


def wait_until(query, message):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        if scalar(query) == "t":
            return
        time.sleep(0.05)
    raise RuntimeError(message)


def race(first_sql, second_sql, *, finish, expected_error=None):
    """Hold transaction A until PostgreSQL reports that B is blocked by A."""
    with tempfile.TemporaryFile(mode="w+t") as first_log:
        first = subprocess.Popen(
            [*PSQL, "-d", DB_NAME, "-q"], stdin=subprocess.PIPE,
            stdout=first_log, stderr=subprocess.STDOUT, text=True,
        )
        second = None
        try:
            first.stdin.write(
                "SET application_name = 'coursework_writer_a';\n"
                "SET idle_in_transaction_session_timeout = '25s';\n"
                f"BEGIN ISOLATION LEVEL READ COMMITTED;\n{first_sql};\n"
            )
            first.stdin.flush()
            wait_until(
                "SELECT EXISTS (SELECT 1 FROM pg_stat_activity "
                "WHERE datname = current_database() AND application_name = 'coursework_writer_a' "
                "AND state = 'idle in transaction' AND query LIKE 'SELECT %')",
                "Первая сессия не завершила операцию внутри открытой транзакции",
            )

            second = subprocess.Popen(
                [*PSQL, "-d", DB_NAME, "-q", "-c",
                 "SET application_name = 'coursework_writer_b'; "
                 "SET statement_timeout = '20s'; "
                 "SET transaction_isolation = 'read committed'; "
                 f"{second_sql}"],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            wait_until(
                "SELECT EXISTS (SELECT 1 FROM pg_stat_activity AS a "
                "JOIN pg_stat_activity AS b ON a.pid = ANY(pg_blocking_pids(b.pid)) "
                "WHERE a.datname = current_database() AND b.datname = current_database() "
                "AND a.application_name = 'coursework_writer_a' "
                "AND b.application_name = 'coursework_writer_b')",
                "PostgreSQL не подтвердил, что вторая сессия ждёт первую",
            )

            first.communicate(f"{finish};\n", timeout=10)
            if first.returncode:
                raise RuntimeError(f"Первая сессия не выполнила {finish}")
            _, error = second.communicate(timeout=10)
            if expected_error is None:
                if second.returncode:
                    raise RuntimeError(error)
            elif second.returncode == 0 or expected_error not in error:
                raise AssertionError(f"Ожидался отказ «{expected_error}», получено: {error}")
        except Exception:
            first_log.seek(0)
            print(first_log.read(), flush=True)
            raise
        finally:
            for process in (first, second):
                if process is not None and process.poll() is None:
                    process.kill()
                    process.wait()


def create_order():
    return int(scalar(f"SELECT create_order({CUSTOMER}, 'Тестовый адрес')"))


def reserve(order_id):
    warehouse = f"choose_order_warehouse(ARRAY[{PRODUCT}], ARRAY[1])"
    return f"SELECT reserve_order_item({order_id}, {PRODUCT}, {warehouse}, 1)"


def concurrent_tests():
    first_order = create_order()
    second_order = create_order()
    race(reserve(first_order), reserve(second_order), finish="COMMIT",
         expected_error="не хватает товара для всего заказа")
    expect(f"SELECT count(*) FROM order_items WHERE order_id = {first_order}", "1")
    expect(f"SELECT count(*) FROM order_items WHERE order_id = {second_order}", "0")
    expect("SELECT available_quantity, reserved_quantity FROM product_stock", "0|1")
    print("OK: последний товар достался одному заказу", flush=True)

    scalar(f"SELECT change_order_status({first_order}, 'cancelled')")
    first_order = create_order()
    race(reserve(first_order), reserve(second_order), finish="ROLLBACK")
    expect(f"SELECT count(*) FROM order_items WHERE order_id = {first_order}", "0")
    expect(f"SELECT count(*) FROM order_items WHERE order_id = {second_order}", "1")
    expect("SELECT available_quantity, reserved_quantity FROM product_stock", "0|1")
    print("OK: ожидающий заказ получил товар после отката первого", flush=True)

    payment = f"SELECT register_payment({second_order}, 60, 'card')"
    race(payment, payment, finish="COMMIT", expected_error="Платёж превышает сумму к оплате")
    expect(f"SELECT payment_count, paid_total, amount_due, status "
           f"FROM order_summary WHERE order_id = {second_order}", "1|60.00|40.00|new")
    print("OK: конкурентная переплата отклонена", flush=True)


def main():
    run_psql("-c", f"CREATE DATABASE {DB_NAME} TEMPLATE template0", database="postgres")
    try:
        for migration in sorted((DB_DIRECTORY / "migrations").glob("*.sql")):
            run_psql("-f", str(migration))
        run_psql("-f", str(DB_DIRECTORY / "tests" / "fixtures.sql"))
        run_psql("-f", str(DB_DIRECTORY / "tests" / "workflow.sql"))
        run_psql("-f", str(DB_DIRECTORY / "tests" / "warehouse_selection.sql"))
        expect("SELECT count(*) FROM orders", "0")
        expect("SELECT available_quantity, reserved_quantity FROM product_stock", "1|0")
        print("OK: заказ, резерв, оплата, доставка, аудит и откат", flush=True)
        run_psql("-f", str(DB_DIRECTORY / "tests" / "reporting.sql"))
        print("OK: продажи, задолженность и остатки на контрольных данных", flush=True)
        concurrent_tests()
    finally:
        run_psql("-c", f"DROP DATABASE {DB_NAME} WITH (FORCE)", database="postgres")


if __name__ == "__main__":
    main()
