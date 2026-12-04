ALTER TABLE orders
    ADD COLUMN idempotency_key VARCHAR(64) NULL AFTER status;

CREATE UNIQUE INDEX uk_orders_idempotency_key ON orders (idempotency_key);
