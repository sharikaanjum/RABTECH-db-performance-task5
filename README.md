# Query Index Tuning, Execution Plans & ACID Transactions

RabTech Academy SQL internship. PostgreSQL project that analyses slow queries on a 200,000-row table with `EXPLAIN ANALYZE`, speeds them up with B-tree, composite and partial indexes, and uses transactions to keep concurrent inventory updates correct.

## Files

| File | Contents |
|---|---|
| `optimization_report.md` | Execution plans, before and after timings, index sizes, transaction results and conclusions |
| `transaction_scripts.sql` | Two-session transaction demonstrations (lost update, `FOR UPDATE`, rollback, guarded update, `CHECK` safety net) and the purchase execution plan |
| `setup.sql` | Tables and generated test data (10,000 customers, 200,000 orders, 100 products) |
| `explain_queries.sql` | The four queries measured with `EXPLAIN ANALYZE` |
| `indexes.sql` | The four `CREATE INDEX` statements and the index size query |

## Headline results

Median of five runs, parallel query disabled for a fair comparison.

| Query | Index | Plan change | Before | After | Improvement |
|---|---|---|---|---|---|
| A: one customer's orders | B-tree | Seq Scan to Bitmap Index Scan | 12.261 ms | 0.124 ms | about 99x |
| B: customer's 2026 orders, newest first | Composite | Seq Scan + Sort to Bitmap Index Scan + Sort | 17.158 ms | 0.115 ms | about 149x |
| C: pending orders | Partial | Seq Scan + Sort to Bitmap Index Scan + Sort | 16.836 ms | 7.147 ms | about 2.4x |
| D: one week's revenue | B-tree | Seq Scan to Bitmap Index Scan | 17.153 ms | 2.497 ms | about 6.9x |

## How to reproduce

1. Create an empty PostgreSQL database and run `setup.sql`.
2. In one query tab run `SET max_parallel_workers_per_gather = 0;`, then run each query in `explain_queries.sql` five times and note the median `Execution Time`. These are the baseline plans (Seq Scan).
3. Run `indexes.sql`, then repeat step 2 in the same tab.
4. Open two query tabs and follow `transaction_scripts.sql`, one step at a time.

Timings depend on the machine, so expect different numbers. The plan shapes and the pages read should match.
