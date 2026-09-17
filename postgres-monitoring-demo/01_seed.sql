\set ON_ERROR_STOP on
\timing on

-- Run as myapp_user. Rerunning fills missing IDs without resetting existing data.
BEGIN;
SET LOCAL lock_timeout = '5s';
CREATE SCHEMA IF NOT EXISTS db_demo;

CREATE TABLE IF NOT EXISTS db_demo.customers (
    id integer PRIMARY KEY,
    name text NOT NULL,
    email text NOT NULL UNIQUE,
    visits bigint NOT NULL DEFAULT 0,
    updated_at timestamptz NOT NULL DEFAULT now()
) WITH (fillfactor = 80);

CREATE TABLE IF NOT EXISTS db_demo.orders (
    id integer PRIMARY KEY,
    customer_id integer NOT NULL REFERENCES db_demo.customers(id),
    amount numeric(12,2) NOT NULL CHECK (amount >= 0),
    status text NOT NULL CHECK (status IN ('pending', 'paid', 'shipped')),
    created_at timestamptz NOT NULL DEFAULT now(),
    notes text NOT NULL
);

CREATE INDEX IF NOT EXISTS orders_customer_created_idx
    ON db_demo.orders (customer_id, created_at DESC);

INSERT INTO db_demo.customers (id, name, email)
SELECT n, 'Demo customer ' || n, 'customer' || n || '@example.test'
FROM generate_series(1, 10000) AS n
ON CONFLICT (id) DO NOTHING;

INSERT INTO db_demo.orders (id, customer_id, amount, status, created_at, notes)
SELECT n,
       ((n - 1) % 10000) + 1,
       round((10 + random() * 990)::numeric, 2),
       (ARRAY['pending', 'paid', 'shipped'])[1 + (n % 3)],
       now() - random() * interval '30 days',
       repeat(md5(n::text), 4)
FROM generate_series(1, 100000) AS n
ON CONFLICT (id) DO NOTHING;
COMMIT;

ANALYZE db_demo.customers;
ANALYZE db_demo.orders;

SELECT 'customers' AS table_name, count(*) AS rows FROM db_demo.customers
UNION ALL
SELECT 'orders', count(*) FROM db_demo.orders;
