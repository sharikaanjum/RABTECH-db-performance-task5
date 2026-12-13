-- ============================================================
-- explain_queries.sql
-- The four queries measured with EXPLAIN ANALYZE.
-- Run each query 5 times in the SAME query tab and record the
-- median Execution Time. Run once before indexes.sql (baseline)
-- and once after (optimised).
-- ============================================================

-- Fair-comparison setting: switch off parallel workers for this session,
-- because their start-up time varies a lot between runs.
SET max_parallel_workers_per_gather = 0;

-- ------------------------------------------------------------
-- Query A: all orders of one customer
-- Business question: a customer calls support, show all their orders.
-- Baseline plan: Seq Scan on orders (median 12.261 ms)
-- Fix: B-tree index on customer_id
-- ------------------------------------------------------------
EXPLAIN ANALYZE
SELECT * FROM orders WHERE customer_id = 4242;

-- ------------------------------------------------------------
-- Query B: one customer's 2026 orders, newest first
-- Baseline plan: Seq Scan + Sort (median 17.158 ms)
-- Fix: composite index on (customer_id, order_date)
-- ------------------------------------------------------------
EXPLAIN ANALYZE
SELECT * FROM orders
WHERE customer_id = 4242 AND order_date >= DATE '2026-01-01'
ORDER BY order_date DESC;

-- ------------------------------------------------------------
-- Query C: pending orders, oldest first
-- Baseline plan: Seq Scan + Sort (median 16.836 ms)
-- Fix: partial index on order_date WHERE status = 'pending'
-- ------------------------------------------------------------
EXPLAIN ANALYZE
SELECT order_id, customer_id, order_date, total_amount
FROM orders
WHERE status = 'pending'
ORDER BY order_date;

-- ------------------------------------------------------------
-- Query D: revenue for one week
-- Baseline plan: Seq Scan + Aggregate (median 17.153 ms)
-- Fix: B-tree index on order_date
-- ------------------------------------------------------------
EXPLAIN ANALYZE
SELECT SUM(total_amount) AS week_revenue
FROM orders
WHERE order_date BETWEEN DATE '2026-03-01' AND DATE '2026-03-07';
