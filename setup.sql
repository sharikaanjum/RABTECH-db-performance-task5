-- Tables
CREATE TABLE customer (
    customer_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name    text NOT NULL,
    city         text NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE orders (
    order_id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id   integer NOT NULL REFERENCES customer (customer_id),
    status        text NOT NULL,
    order_date    date NOT NULL,
    total_amount  numeric(10,2) NOT NULL CHECK (total_amount > 0)
);

CREATE TABLE inventory (
    product_id    integer PRIMARY KEY,
    product_name  text NOT NULL,
    stock         integer NOT NULL CHECK (stock >= 0)
);

-- A fixed seed makes the random data nearly the same on every run
SELECT setseed(0.42);

-- 10,000 customers spread over 10 cities
INSERT INTO customer (full_name, city)
SELECT 'Customer ' || g,
       (ARRAY['Chennai','Mumbai','Delhi','Bengaluru','Hyderabad',
              'Kochi','Pune','Kolkata','Jaipur','Ahmedabad'])[1 + g % 10]
FROM generate_series(1, 10000) AS g;

-- 200,000 orders: random customer, a skewed mix of statuses,
-- dates over two years, and random amounts
INSERT INTO orders (customer_id, status, order_date, total_amount)
SELECT 1 + floor(random() * 10000)::int,
       CASE WHEN s.r < 0.02 THEN 'pending'
            WHEN s.r < 0.05 THEN 'cancelled'
            WHEN s.r < 0.10 THEN 'shipped'
            ELSE 'delivered' END,
       DATE '2025-01-01' + floor(random() * 730)::int,
       round((50 + random() * 49950)::numeric, 2)
FROM (SELECT random() AS r FROM generate_series(1, 200000)) AS s;

-- 100 products with 50 units each
INSERT INTO inventory (product_id, product_name, stock)
SELECT g, 'Product ' || g, 50
FROM generate_series(1, 100) AS g;

-- Tell the planner about the new data (important for accurate plans)
ANALYZE customer;
ANALYZE orders;
ANALYZE inventory;
