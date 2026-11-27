# Kloud Kart: SQL solution

Run order (fresh load of the bundle first: `schema.sql` then `load.sql`):

    ./reset.sh                                   # rebuilds the database from the bundle (edit the connection details inside)
    ./solution/run_all.sh "postgresql://USER:PASS@HOST/DB"   # runs 01..07 in order, ~13 s

| File | Job |
|---|---|
| 01_audit.sql | Read-only. One row per finding (F01-F16) with its count. |
| 02_cleanup.sql | One-shot, single transaction. Quarantines bad rows and logs every repair in schema `dq`. |
| 03_schema_hardening.sql | Identity keys, NOT NULL, CHECKs, foreign keys, indexes, append-only ledger. |
| 04_order_placement.sql | `place_order()` and `cancel_order()`: the overselling fix. |
| 05_reports.sql | `monday_report()`, `monday_top_100()`, running total, category rollup, audit trail. |
| 06_improvement_stock_integrity.sql | Stock-vs-ledger drift monitor (the improvement beyond the brief). |
| 07_verify.sql | Assertions: nothing vanished, stock = ledger, report ties to orders. |

Try it:

    SELECT place_order(100001, 5001, 2);                      -- customer, product, quantity
    SELECT * FROM monday_report(current_date) LIMIT 20;
    SELECT * FROM monday_top_100();
    SELECT * FROM low_stock_rollup(10);
    SELECT * FROM v_stock_audit_trail WHERE product_id = 5001 ORDER BY created_at, log_id;
    SELECT * FROM stock_integrity_status();                   -- should show 0 problems except the legacy orders

Error codes from place_order: KK001 out of stock, KK002 bad quantity / empty order, KK003 unknown customer, KK004 unknown product.

tests/test_race.py and tests/test_extra.py run against a CLONE database called kk_test
(`CREATE DATABASE kk_test TEMPLATE kloudkart`), because the real ledger is append-only.
NOTE: the course's own race_test.py was not available when this was built. Run it as shipped.
