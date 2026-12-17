BEGIN;

CREATE TABLE generated_data_batches (
    batch_name TEXT PRIMARY KEY,
    operational_rows INTEGER NOT NULL CHECK (operational_rows > 0),
    loaded_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

COMMIT;
