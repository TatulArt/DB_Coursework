BEGIN;

CREATE INDEX idx_payments_method_date
    ON payments (method, paid_at DESC, id DESC) INCLUDE (order_id, amount);

CREATE INDEX idx_audit_log_table_date
    ON audit_log (table_name, changed_at DESC, id DESC);

COMMIT;
