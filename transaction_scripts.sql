-- ============================================================
-- transaction_scripts.sql
-- Safe transaction blocks for concurrent inventory updates (ACID).
--
-- Scenario: product 1 has ONE unit left and two customers try to buy
-- it at the same time.
-- Open TWO query tabs on the same database. Each tab is a separate
-- session, so it behaves like a separate shopper.
-- Run the numbered steps in the order shown, switching tabs where
-- indicated. Highlight and run one step at a time.
-- ============================================================

-- Table that records each sale
CREATE TABLE purchase (
    purchase_id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id    integer NOT NULL REFERENCES inventory (product_id),
    customer_id   integer NOT NULL REFERENCES customer (customer_id),
    quantity      integer NOT NULL CHECK (quantity > 0),
    purchased_at  timestamptz NOT NULL DEFAULT now()
);
-- inventory.stock already carries: CHECK (stock >= 0)

-- Final check used after every demo (shows both numbers in one row)
-- SELECT (SELECT stock FROM inventory WHERE product_id = 1) AS stock,
--        (SELECT count(*) FROM purchase WHERE product_id = 1) AS items_sold;


-- ============================================================
-- DEMO 1: THE PROBLEM (no lock) - a lost update
-- ============================================================
-- Reset (either tab)
-- ROLLBACK;
-- DELETE FROM purchase;
-- UPDATE inventory SET stock = 1 WHERE product_id = 1;

-- 1. TAB 1
BEGIN;
SELECT stock FROM inventory WHERE product_id = 1;      -- returns 1

-- 2. TAB 2
BEGIN;
SELECT stock FROM inventory WHERE product_id = 1;      -- also returns 1 (stale soon)

-- 3. TAB 1: shopper 1 buys the last unit
UPDATE inventory SET stock = 0 WHERE product_id = 1;
INSERT INTO purchase (product_id, customer_id, quantity) VALUES (1, 101, 1);
COMMIT;

-- 4. TAB 2: shopper 2 decides from the stale reading and buys it too
UPDATE inventory SET stock = 0 WHERE product_id = 1;
INSERT INTO purchase (product_id, customer_id, quantity) VALUES (1, 202, 1);
COMMIT;

-- RESULT OBSERVED: both tabs read stock = 1; items_sold = 2.
-- Two sales for one unit, and no error was raised.


-- ============================================================
-- DEMO 2: THE FIX - lock the row with SELECT ... FOR UPDATE
-- ============================================================
-- Reset (either tab; run ROLLBACK in both tabs first)
-- DELETE FROM purchase;
-- UPDATE inventory SET stock = 1 WHERE product_id = 1;

-- 1. TAB 1: takes the row lock
BEGIN;
SELECT stock FROM inventory WHERE product_id = 1 FOR UPDATE;   -- returns 1

-- 2. TAB 2: WAITS here until Tab 1 commits or rolls back
BEGIN;
SELECT stock FROM inventory WHERE product_id = 1 FOR UPDATE;

-- 3. TAB 1: buy it (stock = stock - 1 uses the current value) and release the lock
UPDATE inventory SET stock = stock - 1 WHERE product_id = 1;
INSERT INTO purchase (product_id, customer_id, quantity) VALUES (1, 101, 1);
COMMIT;

-- 4. TAB 2: the wait ends and it now sees the real stock (0): sold out
ROLLBACK;

-- RESULT OBSERVED: Tab 2 waited; final stock = 0, items_sold = 1.


-- ============================================================
-- DEMO 3: ATOMICITY - ROLLBACK undoes a half-finished purchase
-- ============================================================
-- 1. Starting stock
SELECT stock FROM inventory WHERE product_id = 2;              -- 50

-- 2. Start the transaction and reduce the stock
BEGIN;
UPDATE inventory SET stock = stock - 3 WHERE product_id = 2;

-- 3. Inside the transaction the change is visible
SELECT stock FROM inventory WHERE product_id = 2;              -- 47

-- 4. Record the sale for a customer that does not exist: FAILS
INSERT INTO purchase (product_id, customer_id, quantity) VALUES (2, 999999, 3);
-- ERROR:  insert or update on table "purchase" violates foreign key constraint
--         "purchase_customer_id_fkey"
-- Key (customer_id)=(999999) is not present in table "customer".
-- SQL state: 23503

-- 5. Undo everything
ROLLBACK;

-- 6. The reduction in step 2 was undone
SELECT stock FROM inventory WHERE product_id = 2;              -- 50

-- RESULT OBSERVED: stock 50 -> 47 -> 50. Nothing disappeared.


-- ============================================================
-- DEMO 4a: GUARDED SINGLE STATEMENT (no explicit lock needed)
-- ============================================================
-- The stock check is part of the UPDATE itself. The application
-- looks at the number of rows changed:
--   UPDATE 1 = the sale went through
--   UPDATE 0 = sold out, do not record a sale
-- Reset: ROLLBACK in both tabs, DELETE FROM purchase;
--        UPDATE inventory SET stock = 1 WHERE product_id = 1;

-- 1. TAB 1
BEGIN;
UPDATE inventory SET stock = stock - 1 WHERE product_id = 1 AND stock >= 1;   -- UPDATE 1

-- 2. TAB 2: waits for Tab 1's uncommitted change to the same row
UPDATE inventory SET stock = stock - 1 WHERE product_id = 1 AND stock >= 1;

-- 3. TAB 1
INSERT INTO purchase (product_id, customer_id, quantity) VALUES (1, 101, 1);
COMMIT;

-- 4. TAB 2: after Tab 1 commits, PostgreSQL re-checks "stock >= 1" against
--    the new stock (0), so the statement changes 0 rows: sold out.

-- RESULT OBSERVED: final stock = 0, items_sold = 1.


-- ============================================================
-- DEMO 4b: SAFETY NET - the CHECK constraint (consistency)
-- ============================================================
-- A careless statement with no stock check
UPDATE inventory SET stock = stock - 5 WHERE product_id = 1;
-- ERROR:  new row for relation "inventory" violates check constraint
--         "inventory_stock_check"
-- Failing row contains (1, Product 1, -5).
-- SQL state: 23514
-- The database refuses to enter an invalid state whatever the application does.


-- ============================================================
-- EXECUTION PLAN of the guarded purchase statement
-- ============================================================
-- Reset: UPDATE inventory SET stock = 50;
-- EXPLAIN ANALYZE really runs the statement, so it is wrapped in a
-- transaction and rolled back.
BEGIN;
EXPLAIN (ANALYZE, BUFFERS)
UPDATE inventory SET stock = stock - 1 WHERE product_id = 5 AND stock >= 1;
ROLLBACK;

-- PLAN OBSERVED:
-- Update on inventory  (cost=0.00..3.50 rows=0 width=0) (actual time=0.155..0.156 rows=0.00 loops=1)
--   Buffers: shared hit=6
--   ->  Seq Scan on inventory  (cost=0.00..3.50 rows=1 width=10) (actual time=0.011..0.016 rows=1.00 loops=1)
--         Filter: ((stock >= 1) AND (product_id = 5))
--         Rows Removed by Filter: 99
--         Buffers: shared hit=2
-- Planning Time: 1.054 ms
-- Execution Time: 0.190 ms
--
-- A Seq Scan is the right choice here: inventory has only 100 rows on 2
-- pages, so reading them all is cheaper than using an index. The Update
-- node shows rows=0 because the statement returns no rows to the caller;
-- the scan found the one matching row and it was changed, then rolled back.
