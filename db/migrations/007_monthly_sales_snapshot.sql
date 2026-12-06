BEGIN;

CREATE MATERIALIZED VIEW monthly_category_sales_snapshot AS
SELECT month_start, category_id, category_name, order_count, units, ordered_amount, max_unit_price
FROM monthly_category_sales;

-- A unique row key allows refresh without blocking readers of the previous snapshot.
CREATE UNIQUE INDEX uq_monthly_category_sales_snapshot
    ON monthly_category_sales_snapshot (month_start, category_id);

CREATE TABLE monthly_sales_refresh_state (
    singleton BOOLEAN PRIMARY KEY DEFAULT TRUE CHECK (singleton),
    refreshed_at TIMESTAMPTZ NOT NULL
);

INSERT INTO monthly_sales_refresh_state (refreshed_at) VALUES (clock_timestamp());

CREATE FUNCTION refresh_monthly_sales() RETURNS TIMESTAMPTZ
LANGUAGE plpgsql AS $$
DECLARE
    refresh_time TIMESTAMPTZ;
BEGIN
    REFRESH MATERIALIZED VIEW CONCURRENTLY monthly_category_sales_snapshot;

    UPDATE monthly_sales_refresh_state SET refreshed_at = clock_timestamp()
    RETURNING refreshed_at INTO refresh_time;
    RETURN refresh_time;
END;
$$;

COMMIT;
