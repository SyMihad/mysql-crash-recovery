-- Dummy data for the demo_shop database. All names and emails are made up.
--
-- Load it after schema.sql:
--   mysql -u root -p demo_shop < data.sql

INSERT INTO customers (id, name, email, city, created_at) VALUES
    (1, 'Alice Rahman',   'alice@example.com',  'Dhaka',      '2024-01-05 10:12:00'),
    (2, 'Bob Karim',      'bob@example.com',    'Chattogram', '2024-01-09 14:30:00'),
    (3, 'Chloe Das',      'chloe@example.com',  'Sylhet',     '2024-02-11 09:01:00'),
    (4, 'David Hossain',  'david@example.com',  'Khulna',     '2024-02-20 18:45:00'),
    (5, 'Eva Akter',      'eva@example.com',    'Rajshahi',   '2024-03-02 11:20:00'),
    (6, 'Farhan Islam',   'farhan@example.com', 'Dhaka',      '2024-03-15 16:05:00'),
    (7, 'Grace Sultana',  'grace@example.com',  NULL,         '2024-04-01 08:00:00'),
    (8, 'Hasan Chowdhury','hasan@example.com',  'Barishal',   '2024-04-18 20:10:00');

INSERT INTO products (id, sku, name, price, stock) VALUES
    (1, 'KB-001',  'Mechanical keyboard', 4500.00, 25),
    (2, 'MS-002',  'Wireless mouse',      1200.00, 80),
    (3, 'MN-003',  '24" monitor',        16500.00, 10),
    (4, 'HD-004',  'USB-C hub',           2300.00, 40),
    (5, 'SS-005',  '1 TB SSD',            8900.00, 15),
    (6, 'WC-006',  'HD webcam',           3200.00,  0);

INSERT INTO orders (id, customer_id, status, total, ordered_at) VALUES
    (1, 1, 'shipped',   5700.00, '2024-05-01 12:00:00'),
    (2, 2, 'paid',     16500.00, '2024-05-02 15:30:00'),
    (3, 1, 'pending',   2300.00, '2024-05-03 09:15:00'),
    (4, 3, 'cancelled', 1200.00, '2024-05-04 19:40:00'),
    (5, 5, 'shipped',  11200.00, '2024-05-06 10:05:00'),
    (6, 6, 'paid',      9000.00, '2024-05-07 13:22:00');

INSERT INTO order_items (order_id, product_id, quantity, unit_price) VALUES
    (1, 1, 1, 4500.00),
    (1, 2, 1, 1200.00),
    (2, 3, 1, 16500.00),
    (3, 4, 1, 2300.00),
    (4, 2, 1, 1200.00),
    (5, 5, 1, 8900.00),
    (5, 4, 1, 2300.00),
    (6, 6, 1, 3200.00),
    (6, 2, 2, 1200.00),
    (6, 4, 1, 2300.00);

INSERT INTO settings (name, value) VALUES
    ('shop_name',      'Demo Shop'),
    ('currency',       'BDT'),
    ('tax_percent',    '5'),
    ('orders_enabled', '1');

-- A few thousand rows, so the tables are not trivially small.
SET SESSION cte_max_recursion_depth = 10000;
INSERT INTO notification_logs (customer_id, message, sent_at)
WITH RECURSIVE seq (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 2000)
SELECT 1 + (n % 8),
       CONCAT('Notification #', n),
       '2024-05-01 00:00:00' + INTERVAL n MINUTE
FROM seq;

INSERT INTO product_view_statistics (product_id, views) VALUES
    (1, 1520), (2, 3310), (3, 870), (4, 1405), (5, 990), (6, 120);

INSERT INTO product_view_stats_daily (product_id, day, views)
WITH RECURSIVE days (d) AS (SELECT 0 UNION ALL SELECT d + 1 FROM days WHERE d < 29)
SELECT p.id, '2024-05-01' + INTERVAL days.d DAY, (p.id * 7 + days.d * 3) % 50
FROM products p CROSS JOIN days;
