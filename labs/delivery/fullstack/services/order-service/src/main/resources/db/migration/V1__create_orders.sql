CREATE TABLE IF NOT EXISTS orders (
    id            VARCHAR(36)    NOT NULL PRIMARY KEY,
    sku           VARCHAR(64)    NOT NULL,
    qty           INT            NOT NULL,
    amount        DECIMAL(12, 2) NOT NULL,
    currency      VARCHAR(8)     NOT NULL,
    status        VARCHAR(16)    NOT NULL,
    payment_tx_id VARCHAR(64)    NULL,
    reason        VARCHAR(255)   NULL,
    created_at    DATETIME(3)    NOT NULL,
    updated_at    DATETIME(3)    NOT NULL,
    KEY idx_orders_created_at (created_at),
    KEY idx_orders_status (status)
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci;
