-- ============================================================
-- indexes.sql
-- The four indexes created to turn sequential scans into index scans.
-- Run after the baseline measurements in explain_queries.sql.
-- ============================================================

-- Index 1: B-tree on customer_id (Query A)
-- Plan change: Seq Scan -> Bitmap Index Scan, 1,620 pages -> 20 pages
CREATE INDEX idx_orders_customer ON orders (customer_id);

-- Index 2: composite index (Query B)
-- Equality column first (customer_id), range / sort column second (order_date).
-- Both conditions are answered inside the index: 20 pages -> 9 pages.
CREATE INDEX idx_orders_cust_date ON orders (customer_id, order_date);

-- Index 3: partial index (Query C)
-- Stores only the ~2% of rows that are pending: 64 kB instead of 4,400 kB.
-- The query's WHERE clause must match the index condition exactly.
CREATE INDEX idx_orders_pending ON orders (order_date) WHERE status = 'pending';

-- Index 4: B-tree on order_date (Query D)
-- The composite index starts with customer_id, so it cannot serve a
-- date-only condition.
CREATE INDEX idx_orders_date ON orders (order_date);

-- Refresh planner statistics
ANALYZE orders;

-- Index sizes (the cost side of indexing)
SELECT indexrelname AS index_name,
       pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_stat_user_indexes
WHERE relname = 'orders'
ORDER BY pg_relation_size(indexrelid) DESC;

-- Optional clean-up: idx_orders_customer is redundant because
-- idx_orders_cust_date starts with the same column.
-- DROP INDEX idx_orders_customer;
