-- Demo database for mysql-crash-recovery: structure only.
--
-- A small online shop that mixes InnoDB and MyISAM tables, with foreign
-- keys between the InnoDB tables. Two MyISAM tables have names whose first
-- 16 characters are the same ("product_view_sta"), which is the tricky case
-- for finding the right .sdi file.
--
-- Load it into an empty database:
--   mysql -u root -p demo_shop < schema.sql

SET FOREIGN_KEY_CHECKS = 0;

-- ---------- InnoDB ----------

CREATE TABLE customers (
    id          INT UNSIGNED NOT NULL AUTO_INCREMENT,
    name        VARCHAR(100) NOT NULL,
    email       VARCHAR(150) NOT NULL,
    city        VARCHAR(60)  DEFAULT NULL,
    created_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (id),
    UNIQUE KEY uq_customers_email (email)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE products (
    id          INT UNSIGNED  NOT NULL AUTO_INCREMENT,
    sku         VARCHAR(30)   NOT NULL,
    name        VARCHAR(150)  NOT NULL,
    price       DECIMAL(10,2) NOT NULL,
    stock       INT           NOT NULL DEFAULT 0,
    PRIMARY KEY (id),
    UNIQUE KEY uq_products_sku (sku)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE orders (
    id           INT UNSIGNED  NOT NULL AUTO_INCREMENT,
    customer_id  INT UNSIGNED  NOT NULL,
    status       ENUM('pending','paid','shipped','cancelled') NOT NULL DEFAULT 'pending',
    total        DECIMAL(10,2) NOT NULL DEFAULT 0.00,
    ordered_at   DATETIME      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (id),
    KEY idx_orders_customer (customer_id),
    CONSTRAINT fk_orders_customer FOREIGN KEY (customer_id) REFERENCES customers (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE order_items (
    id          INT UNSIGNED  NOT NULL AUTO_INCREMENT,
    order_id    INT UNSIGNED  NOT NULL,
    product_id  INT UNSIGNED  NOT NULL,
    quantity    INT           NOT NULL,
    unit_price  DECIMAL(10,2) NOT NULL,
    PRIMARY KEY (id),
    KEY idx_items_order (order_id),
    KEY idx_items_product (product_id),
    CONSTRAINT fk_items_order   FOREIGN KEY (order_id)   REFERENCES orders (id),
    CONSTRAINT fk_items_product FOREIGN KEY (product_id) REFERENCES products (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---------- MyISAM ----------

CREATE TABLE settings (
    name   VARCHAR(50)  NOT NULL,
    value  VARCHAR(255) NOT NULL,
    PRIMARY KEY (name)
) ENGINE=MyISAM DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE notification_logs (
    id          INT UNSIGNED NOT NULL AUTO_INCREMENT,
    customer_id INT UNSIGNED NOT NULL,
    message     VARCHAR(255) NOT NULL,
    sent_at     DATETIME     NOT NULL,
    PRIMARY KEY (id),
    KEY idx_notif_customer (customer_id)
) ENGINE=MyISAM DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE product_view_statistics (
    product_id  INT UNSIGNED NOT NULL,
    views       INT UNSIGNED NOT NULL DEFAULT 0,
    PRIMARY KEY (product_id)
) ENGINE=MyISAM DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE product_view_stats_daily (
    product_id  INT UNSIGNED NOT NULL,
    day         DATE         NOT NULL,
    views       INT UNSIGNED NOT NULL DEFAULT 0,
    PRIMARY KEY (product_id, day)
) ENGINE=MyISAM DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

SET FOREIGN_KEY_CHECKS = 1;
