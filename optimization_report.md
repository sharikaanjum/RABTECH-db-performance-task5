# Query Index Tuning, Execution Plans & ACID Transactions

RabTech Academy SQL internship. This report records how four slow queries on a 200,000-row table were analysed with `EXPLAIN ANALYZE`, how four indexes changed their execution plans and timings, and how inventory updates were made safe under concurrent access with transactions.

All timings and plans below were measured on my own machine. Absolute numbers will differ on other hardware, so the plan shapes (Seq Scan vs Index Scan) and the pages read are the most reliable evidence.

## 1. Environment and test data

| Item | Value |
|---|---|
| Database | PostgreSQL 19, run through pgAdmin 4 |
| Setup script | `setup.sql` (tables, generated data, `ANALYZE`) |
| `customer` | 10,000 rows |
| `orders` | 200,000 rows: random customer, skewed status mix (about 2% pending), dates over two years, random amounts |
| `inventory` | 100 products, 50 units each |
| `orders` table size | 1,620 pages of 8 kB, about 12.9 MB |

The data is generated with `generate_series` and `random()`. `orders.customer_id` has a foreign key but, as PostgreSQL does not index foreign keys automatically, no index at the start. The only index on `orders` at baseline is the primary key.

## 2. Measurement method

1. Each query was run with `EXPLAIN ANALYZE`.
2. Every query was run five times in the same pgAdmin tab. The **median** of the five `Execution Time` values is reported, because the first run is often slower while data is loaded into memory.
3. Parallel query was switched off for the whole session with `SET max_parallel_workers_per_gather = 0;`.

Why parallel query was switched off: my first measurements used a `Parallel Seq Scan`. The scan itself took about 7 to 9 ms, but the `Gather` step above it added between 100 and 190 ms of worker start-up time that changed from run to run (Query B: 190.9, 176.3 and 107.6 ms). That start-up cost is not a property of the query, and the indexed plans are not parallel, so I compared plain single-process plans for a fair before and after.

## 3. Summary of results

| Query | Index added | Plan before | Plan after | Pages read | Median before | Median after | Improvement |
|---|---|---|---|---|---|---|---|
| A: all orders of one customer | B-tree on `customer_id` | Seq Scan | Bitmap Index Scan | 1,620 to 20 | 12.261 ms | 0.124 ms | about 99x |
| B: one customer's 2026 orders, newest first | Composite on `(customer_id, order_date)` | Seq Scan + Sort | Bitmap Index Scan + Sort | 1,620 to 9 | 17.158 ms | 0.115 ms | about 149x |
| C: pending orders, oldest first | Partial on `(order_date) WHERE status = 'pending'` | Seq Scan + Sort | Bitmap Index Scan + Sort | 1,620 to 1,498 | 16.836 ms | 7.147 ms | about 2.4x |
| D: revenue for one week | B-tree on `order_date` | Seq Scan + Aggregate | Bitmap Index Scan + Aggregate | 1,620 to 1,118 | 17.153 ms | 2.497 ms | about 6.9x |

The planner's own cost estimate for each query's top node fell as well: A from 4,120 to 78, B from 4,620 to 43 (78 with the single-column index), C from 4,363 to 1,960 and D from 4,625 to 1,765.

## 4. Query-by-query analysis

### Query A: all orders of one customer (B-tree index)

```sql
SELECT * FROM orders WHERE customer_id = 4242;
```

Before, without an index:

```
Seq Scan on orders  (cost=0.00..4120.00 rows=20 width=29) (actual time=0.422..12.755 rows=18.00 loops=1)
  Filter: (customer_id = 4242)
  Rows Removed by Filter: 199982
  Buffers: shared hit=1620
Execution Time: 12.790 ms
```

The query returns 18 rows, but PostgreSQL read all 1,620 pages and discarded 199,982 rows.

```sql
CREATE INDEX idx_orders_customer ON orders (customer_id);
```

After:

```
Bitmap Heap Scan on orders  (cost=4.45..78.03 rows=20 width=29) (actual time=0.069..0.104 rows=18.00 loops=1)
  Recheck Cond: (customer_id = 4242)
  Heap Blocks: exact=18
  Buffers: shared hit=20
  ->  Bitmap Index Scan on idx_orders_customer  (cost=0.00..4.45 rows=20 width=0)
        Index Cond: (customer_id = 4242)
Execution Time: 0.146 ms
```

| Run | 1 | 2 | 3 | 4 | 5 | Median |
|---|---|---|---|---|---|---|
| Before (ms) | 12.790 | 11.062 | 12.261 | 10.258 | 12.574 | **12.261** |
| After (ms) | 0.411 (cold) | 0.146 | 0.111 | 0.114 | 0.124 | **0.124** |

Only 20 pages were read instead of 1,620. The very first indexed run was slower (0.411 ms) because two index pages had to be read from disk, which is why the median is used.

### Query B: one customer's 2026 orders, newest first (composite index)

```sql
SELECT * FROM orders
WHERE customer_id = 4242 AND order_date >= DATE '2026-01-01'
ORDER BY order_date DESC;
```

Before: a `Seq Scan` with `Rows Removed by Filter: 199994` followed by a `Sort`, 17.158 ms (median).

With only the single-column index from Query A, the plan became `Bitmap Index Scan on idx_orders_customer` followed by a `Sort`, with median 0.126 ms. The index found all 18 of the customer's orders, and PostgreSQL then discarded 12 of them with a filter on `order_date` (`Rows Removed by Filter: 12`).

```sql
CREATE INDEX idx_orders_cust_date ON orders (customer_id, order_date);
```

After the composite index:

```
Sort  (cost=42.48..42.51 rows=10 width=29) (actual time=0.073..0.074 rows=6.00 loops=1)
  Sort Key: order_date DESC
  Sort Method: quicksort  Memory: 25kB
  Buffers: shared hit=9
  ->  Bitmap Heap Scan on orders  (cost=4.52..42.32 rows=10 width=29)
        Recheck Cond: ((customer_id = 4242) AND (order_date >= '2026-01-01'::date))
        Heap Blocks: exact=6
        ->  Bitmap Index Scan on idx_orders_cust_date  (cost=0.00..4.52 rows=10 width=0)
              Index Cond: ((customer_id = 4242) AND (order_date >= '2026-01-01'::date))
Execution Time: 0.110 ms
```

| Run | 1 | 2 | 3 | 4 | 5 | Median |
|---|---|---|---|---|---|---|
| Before (ms) | 17.158 | 13.192 | 13.208 | 19.207 | 17.380 | **17.158** |
| Single-column index (ms) | 0.202 | 0.110 | 0.127 | 0.106 | 0.126 | **0.126** |
| Composite index (ms) | 0.184 | 0.158 | 0.110 | 0.115 | 0.094 | **0.115** |

What the composite index changed compared with the single-column index: both conditions now sit inside the index condition, only the 6 matching rows are fetched (the 12 rows that used to be discarded are never read), pages read fell from 20 to 9 and the planner cost fell from 78 to 42. The time difference (0.126 ms against 0.115 ms) is within measurement noise at this table size.

I expected PostgreSQL to read the index backwards and skip the `Sort`. It kept the `Sort`, because only 6 rows come back and sorting 6 rows costs almost nothing, so reading the index in order gave no benefit. The column order matters: the equality column (`customer_id`) comes first and the range column (`order_date`) second.

### Query C: pending orders (partial index)

```sql
SELECT order_id, customer_id, order_date, total_amount
FROM orders WHERE status = 'pending' ORDER BY order_date;
```

Before: `Seq Scan` with `Rows Removed by Filter: 196023`, then a `Sort`; 3,977 rows returned, 16.836 ms (median).

```sql
CREATE INDEX idx_orders_pending ON orders (order_date) WHERE status = 'pending';
```

After:

```
Sort  (cost=1950.72..1960.49 rows=3907 width=20) (actual time=5.474..5.802 rows=3977.00 loops=1)
  Sort Key: order_date
  Sort Method: quicksort  Memory: 252kB
  Buffers: shared hit=1498
  ->  Bitmap Heap Scan on orders  (cost=48.79..1717.63 rows=3907 width=20)
        Recheck Cond: (status = 'pending'::text)
        Heap Blocks: exact=1491
        ->  Bitmap Index Scan on idx_orders_pending  (cost=0.00..47.81 rows=3907 width=0)
Execution Time: 6.246 ms
```

| Run | 1 | 2 | 3 | 4 | 5 | Median |
|---|---|---|---|---|---|---|
| Before (ms) | 16.836 | 15.344 | 17.815 | 13.545 | 19.131 | **16.836** |
| After (ms) | 7.147 | 6.246 | 7.273 | 7.502 | 4.091 | **7.147** |

The gain is modest (about 2.4x) because the 3,977 pending orders are scattered across 1,491 of the table's 1,620 pages, so PostgreSQL still has to visit almost every page to fetch them, and a bitmap scan does not return rows in date order, so the `Sort` remains.

The strength of the partial index is its size: **64 kB, against 4,400 kB for the composite index, about 69 times smaller**. It stores only the pending rows, so it costs almost nothing to maintain on writes. The query's `WHERE status = 'pending'` must match the index's condition exactly for PostgreSQL to use it.

### Query D: revenue for one week (B-tree on the date)

```sql
SELECT SUM(total_amount) AS week_revenue
FROM orders WHERE order_date BETWEEN DATE '2026-03-01' AND DATE '2026-03-07';
```

Before: `Seq Scan` with `Rows Removed by Filter: 198120` under an `Aggregate`, 17.153 ms (median).

```sql
CREATE INDEX idx_orders_date ON orders (order_date);
```

After:

```
Aggregate  (cost=1765.37..1765.38 rows=1 width=32) (actual time=2.449..2.451 rows=1.00 loops=1)
  Buffers: shared hit=1118
  ->  Bitmap Heap Scan on orders  (cost=28.18..1760.51 rows=1940 width=8)
        Recheck Cond: ((order_date >= '2026-03-01'::date) AND (order_date <= '2026-03-07'::date))
        Heap Blocks: exact=1114
        ->  Bitmap Index Scan on idx_orders_date  (cost=0.00..27.70 rows=1940 width=0)
Execution Time: 2.497 ms
```

| Run | 1 | 2 | 3 | 4 | 5 | Median |
|---|---|---|---|---|---|---|
| Before (ms) | 14.279 | 19.746 | 19.344 | 17.153 | 13.992 | **17.153** |
| After (ms) | 2.318 | 2.497 | 2.691 | 2.770 | 1.724 | **2.497** |

The composite index `(customer_id, order_date)` cannot serve this query, because an index is only useful for conditions on its leading column. A date-only query needs its own index on `order_date`.

The week's 1,880 orders lie on 1,114 pages because the test data gives each row a random date. In a real orders table, rows arrive in date order, so one week would sit on a handful of adjacent pages and the improvement would be much larger.

## 5. The cost of the indexes

| Index | Size | Used by |
|---|---|---|
| `orders_pkey` (automatic) | 4,408 kB | lookups by `order_id` |
| `idx_orders_cust_date` | 4,400 kB | Query B (and A) |
| `idx_orders_customer` | 1,568 kB | Query A |
| `idx_orders_date` | 1,448 kB | Query D |
| `idx_orders_pending` | 64 kB | Query C |

The four indexes added during this task take 7,480 kB, about 58% of the 12,960 kB table. Every `INSERT`, and every `UPDATE` that changes an indexed column, must also update each index, so indexes are a trade of write speed and disk space for read speed.

`idx_orders_customer` is now redundant: `idx_orders_cust_date` starts with the same column and can answer the same queries. It was kept so the Query A measurements match the plans shown above. In production it could be dropped to save 1,568 kB and some write work.

## 6. ACID transactions on concurrent inventory updates

The scenario: product 1 has one unit left and two customers try to buy it at the same time. A `purchase` table records each sale, and `inventory.stock` carries the rule `CHECK (stock >= 0)`. Two pgAdmin Query Tool tabs acted as two separate database sessions. The full scripts are in `transaction_scripts.sql`.

| Demo | Technique | Result |
|---|---|---|
| 1. The problem | Both sessions read the stock without a lock, then both wrote `stock = 0` and recorded a sale | Both read `1`. **`items_sold = 2` for one unit of stock**, with no error raised (a lost update). |
| 2. The fix | `SELECT ... FOR UPDATE` locks the row for the rest of the transaction | Tab 2 **waited** until Tab 1 committed, then saw the real stock and rolled back. Final: `stock = 0`, **`items_sold = 1`**. |
| 3. Atomicity | Reduce the stock, then insert a purchase for a non-existent customer, inside one transaction | The insert failed with `23503` (foreign key). After `ROLLBACK` the stock was back to **50** (it was 50, then 47 inside the transaction, then 50). |
| 4a. Guarded single statement | `UPDATE inventory SET stock = stock - 1 WHERE product_id = 1 AND stock >= 1`, checking how many rows changed | Final: `stock = 0`, `items_sold = 1`. The second session cannot take the last unit, because the condition is re-checked against the committed stock. |
| 4b. Safety net | A careless `UPDATE ... SET stock = stock - 5` with no stock check | Rejected with `23514`: `new row for relation "inventory" violates check constraint "inventory_stock_check"`, failing row `(1, Product 1, -5)`. |

How the four ACID guarantees were shown:

| Property | Shown by |
|---|---|
| Atomicity | Demo 3: a failed second step undid the first step |
| Consistency | Demo 4b: the `CHECK` constraint refused a negative stock |
| Isolation | Demos 2 and 4a: the second session waited for the first and then saw its committed result |
| Durability | The `COMMIT` in Demos 2 and 4a: the sale persisted after the transaction ended |

Two safe patterns for the application: lock first with `FOR UPDATE`, or put the stock condition inside the `UPDATE` and check the number of rows changed (0 means sold out). Setting `stock = stock - 1` in the database, rather than computing a new number in the application, avoids using a stale value.

### Execution plan of the purchase statement

```sql
BEGIN;
EXPLAIN (ANALYZE, BUFFERS)
UPDATE inventory SET stock = stock - 1 WHERE product_id = 5 AND stock >= 1;
ROLLBACK;
```

```
Update on inventory  (cost=0.00..3.50 rows=0 width=0) (actual time=0.155..0.156 rows=0.00 loops=1)
  Buffers: shared hit=6
  ->  Seq Scan on inventory  (cost=0.00..3.50 rows=1 width=10) (actual time=0.011..0.016 rows=1.00 loops=1)
        Filter: ((stock >= 1) AND (product_id = 5))
        Rows Removed by Filter: 99
        Buffers: shared hit=2
Planning Time: 1.054 ms
Execution Time: 0.190 ms
```

The scan found the one matching row and `Update` changed it. The `Update` node shows `rows=0` because the statement returns no rows to the caller. A `Seq Scan` is the correct choice here: `inventory` holds only 100 rows on 2 pages, so reading them all is cheaper than going through an index. The `ROLLBACK` restored the stock, since `EXPLAIN ANALYZE` really runs the statement.

## 7. Conclusions

1. **Read the plan first.** In all four baselines the plan was a `Seq Scan` that read all 1,620 pages and discarded almost every row.
2. **How much an index helps depends on how many pages the matching rows are spread over.** Queries A and B return 18 and 6 rows from 20 or fewer pages and improved by about 100x and 150x. Queries C and D return thousands of rows scattered over more than 1,000 pages and improved by 2.4x and 6.9x.
3. **Column order matters in a composite index**: the equality column first, then the range column. An index helps only conditions on its leading column, which is why Query D needed its own index.
4. **Partial indexes are cheap.** The pending-orders index is 69 times smaller than the composite index.
5. **The planner decides.** I predicted a backward index scan without a `Sort` for Query B, but the planner correctly judged a sort of 6 rows to be free.
6. **A concurrency bug can produce no error at all.** Demo 1 oversold the stock silently. A row lock (`FOR UPDATE`), or a guarded `UPDATE` with its row count checked, prevents it, and the `CHECK` constraint remains as the last line of defence.

## 8. Limitations

- Timings come from one local machine with the data fully in memory, so differences are smaller than on a large disk-bound database.
- The test data is random, so rows with similar dates are not stored together. This understates the benefit of the date and status indexes.
- Parallel query was disabled for fair comparison. In production, PostgreSQL may use parallel scans.
- Each figure is the median of five runs in one session, not a statistical benchmark.
- Concurrency was tested with two sessions, not with a load-testing tool.

## 9. Files

| File | Contents |
|---|---|
| `setup.sql` | Tables and generated test data |
| `explain_queries.sql` | The four queries measured with `EXPLAIN ANALYZE` |
| `indexes.sql` | The four `CREATE INDEX` statements and the size query |
| `transaction_scripts.sql` | The transaction demonstrations and the purchase plan |
| `optimization_report.md` | This report |
