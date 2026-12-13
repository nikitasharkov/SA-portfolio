-- PDM: БД сервиса заказов (PostgreSQL 13+)
-- Нормализация до 3НФ, поддержка паттерна Transactional Outbox

CREATE TABLE customers (
    id            UUID         NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    full_name     VARCHAR(255) NOT NULL,
    phone_number  VARCHAR(20)  NOT NULL UNIQUE,
    email         VARCHAR(255) UNIQUE,
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE TABLE orders (
    id                UUID          NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
    customer_id       UUID          NOT NULL REFERENCES customers (id),
    status            VARCHAR(20)   NOT NULL DEFAULT 'CREATED'
                      CHECK (status IN ('CREATED','PAID','PACKING','SHIPPED','DELIVERED','CANCELLED')),
    total_amount      NUMERIC(12,2) NOT NULL CHECK (total_amount >= 0),
    delivery_address  TEXT          NOT NULL,
    created_at        TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    updated_at        TIMESTAMPTZ   NOT NULL DEFAULT NOW()
);

CREATE TABLE order_items (
    id            BIGSERIAL     PRIMARY KEY,
    order_id      UUID          NOT NULL REFERENCES orders (id) ON DELETE CASCADE,
    product_id    UUID          NOT NULL,
    product_name  VARCHAR(255)  NOT NULL,
    quantity      INTEGER       NOT NULL CHECK (quantity > 0),
    unit_price    NUMERIC(12,2) NOT NULL CHECK (unit_price >= 0),
    created_at    TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ   NOT NULL DEFAULT NOW()
);

-- Кратность orders 1 -- 1..* order_status_history:
-- при создании заказа в той же транзакции пишется первая запись (NULL -> 'CREATED')
CREATE TABLE order_status_history (
    id               BIGSERIAL    PRIMARY KEY,
    order_id         UUID         NOT NULL REFERENCES orders (id) ON DELETE CASCADE,
    previous_status  VARCHAR(20)
                     CHECK (previous_status IN ('CREATED','PAID','PACKING','SHIPPED','DELIVERED','CANCELLED')),
    new_status       VARCHAR(20)  NOT NULL
                     CHECK (new_status IN ('CREATED','PAID','PACKING','SHIPPED','DELIVERED','CANCELLED')),
    changed_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE TABLE outbox (
    id              BIGSERIAL     PRIMARY KEY,
    event_id        UUID          NOT NULL UNIQUE DEFAULT gen_random_uuid(),
    aggregate_type  VARCHAR(50)   NOT NULL,          -- например, 'Order'
    aggregate_id    UUID          NOT NULL,          -- id заказа
    event_type      VARCHAR(100)  NOT NULL,          -- OrderCreated, OrderPaid, ...
    payload         JSONB         NOT NULL,
    created_at      TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    sent_at         TIMESTAMPTZ,                     -- NULL = ещё не отправлено в Kafka
    retry_count     INTEGER       NOT NULL DEFAULT 0 CHECK (retry_count >= 0)
);

CREATE INDEX idx_orders_customer_id        ON orders (customer_id);
CREATE INDEX idx_order_items_order_id      ON order_items (order_id);
CREATE INDEX idx_status_history_order_id   ON order_status_history (order_id, changed_at);
-- Частичный индекс для relay: быстро выбирает неотправленные события
CREATE INDEX idx_outbox_unsent             ON outbox (created_at) WHERE sent_at IS NULL;

-- Пример: создание заказа в одной транзакции
-- BEGIN;
--   INSERT INTO orders (id, customer_id, total_amount, delivery_address) VALUES (...);
--   INSERT INTO order_items (order_id, product_id, product_name, quantity, unit_price) VALUES (...);
--   INSERT INTO order_status_history (order_id, previous_status, new_status) VALUES (:order_id, NULL, 'CREATED');
--   INSERT INTO outbox (aggregate_type, aggregate_id, event_type, payload)
--     VALUES ('Order', :order_id, 'OrderCreated', '{...}'::jsonb);
-- COMMIT;
