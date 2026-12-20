"""Measure the same queries with and without the candidate indexes."""

import argparse
import json
from pathlib import Path
import statistics
import subprocess

ROOT = Path(__file__).resolve().parents[2]
DATABASE = "coursework_benchmark"
RUNS = 9
QUERIES = {
    "recent_orders": """
        SELECT *
        FROM order_summary
        ORDER BY ordered_at DESC, order_id DESC
        LIMIT 50
    """,
    "bank_transfers": """
        SELECT id, order_id, amount, paid_at
        FROM payments
        WHERE method = 'transfer'
          AND paid_at >= TIMESTAMPTZ '2026-10-01 00:00+03'
          AND paid_at < TIMESTAMPTZ '2026-10-08 00:00+03'
        ORDER BY paid_at DESC, id DESC
        LIMIT 50
    """,
    "payment_audit": """
        SELECT id, record_id, operation, changed_at, changed_by_employee_id
        FROM audit_log
        WHERE table_name = 'payments'
        ORDER BY changed_at DESC, id DESC
        LIMIT 50
    """,
}


def build_script():
    indexes = (ROOT / "db/migrations/009_reporting_indexes.sql").read_text().strip()
    indexes = indexes.removeprefix("BEGIN;").removesuffix("COMMIT;")
    script = [
        "BEGIN ISOLATION LEVEL REPEATABLE READ;",
        "SET LOCAL jit = off;",
        "DROP INDEX IF EXISTS idx_orders_recent, idx_payments_method_date, idx_audit_log_table_date;",
        "\\echo @@environment",
        "SELECT version();",
        "SELECT operational_rows FROM generated_data_batches WHERE batch_name = 'benchmark';",
        "SELECT current_setting('shared_buffers'), current_setting('work_mem'),"
        " current_setting('max_parallel_workers_per_gather');",
    ]

    for phase in ("before", "after"):
        if phase == "before":
            for name, query in QUERIES.items():
                script.append(f"CREATE TEMP TABLE expected_{name} AS {query};")
        else:
            script.extend(["CREATE INDEX idx_orders_recent ON orders (ordered_at DESC, id DESC);", indexes])
            script.extend([
                "\\echo @@index_sizes",
                "SELECT name, pg_relation_size(name::regclass) FROM unnest(ARRAY["
                "'idx_orders_recent', 'idx_payments_method_date', 'idx_audit_log_table_date']) AS names(name);",
            ])
            for name, query in QUERIES.items():
                script.append(f"""
                    DO $$
                    BEGIN
                        IF EXISTS (
                            WITH actual AS ({query})
                            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected_{name})
                            UNION ALL
                            (SELECT * FROM expected_{name} EXCEPT ALL SELECT * FROM actual)
                        ) THEN
                            RAISE EXCEPTION 'Results changed: {name}';
                        END IF;
                    END;
                    $$;
                """)

        for run in range(RUNS + 1):
            for name, query in QUERIES.items():
                script.append(f"\\echo @@{phase}.{name}.{run}")
                script.append(f"EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) {query};")

        for name, query in QUERIES.items():
            script.append(f"\\echo @@{phase}.{name}.plan")
            script.append(f"EXPLAIN (ANALYZE, BUFFERS) {query};")

    script.append("ROLLBACK;")
    return "\n".join(script) + "\n"


def parse_sections(output):
    sections = {}
    for chunk in output.split("@@")[1:]:
        name, _, data = chunk.partition("\n")
        sections[name.strip()] = data.strip()
    return sections


def summary_table(sections):
    print("Запрос | Фаза | Медиана, мс | Мин–макс, мс | Shared hit | Shared read")
    print("---|---|---:|---:|---:|---:")
    for name in QUERIES:
        for phase in ("before", "after"):
            samples = [json.loads(sections[f"{phase}.{name}.{run}"])[0] for run in range(1, RUNS + 1)]
            elapsed = [sample["Execution Time"] for sample in samples]
            hits = [sample["Plan"]["Shared Hit Blocks"] for sample in samples]
            reads = [sample["Plan"]["Shared Read Blocks"] for sample in samples]
            print(f"{name} | {phase} | {statistics.median(elapsed):.3f} | "
                  f"{min(elapsed):.3f}–{max(elapsed):.3f} | "
                  f"{statistics.median(hits):g} | {statistics.median(reads):g}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--plans", type=Path, help="save physical plans and environment details to this file")
    args = parser.parse_args()
    result = subprocess.run(
        ["docker", "compose", "-f", "compose/compose.yaml", "exec", "-T", "db",
         "psql", "-XqAt", "-v", "ON_ERROR_STOP=1", "-U", "coursework", "-d", DATABASE, "-f", "-"],
        input=build_script(), text=True, capture_output=True, check=True, cwd=ROOT,
    )
    sections = parse_sections(result.stdout)
    for part in ("environment", "index_sizes"):
        print(sections[part])
        print()
    summary_table(sections)
    if args.plans:
        plans = [sections["environment"], "Index sizes (bytes)\n" + sections["index_sizes"]]
        for name in QUERIES:
            for phase in ("before", "after"):
                plans.append(f"{name} / {phase}\n{sections[f'{phase}.{name}.plan']}")
        args.plans.write_text("\n\n".join(plans) + "\n")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.stderr.strip()) from error
