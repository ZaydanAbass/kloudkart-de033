-- 07_verify.sql : assertions. Any failure aborts with a clear message. Run last.
--\set ON_ERROR_STOP on
DO $$
DECLARE n bigint; a numeric; b numeric;
BEGIN
  -- row accounting: nothing vanished without a quarantine record
  SELECT count(*) INTO n FROM order_items;
  IF n + (SELECT count(*) FROM dq.order_items_ghost) + (SELECT count(*) FROM dq.order_items_duplicate_copies) <> 336559
    THEN RAISE EXCEPTION 'order_items accounting broken'; END IF;
  IF (SELECT count(*) FROM inventory_log) - (SELECT count(*) FROM dq.stock_cutover WHERE drift<>0) - (SELECT count(*) FROM dq.stock_cutover WHERE was_negative)
     + (SELECT count(*) FROM dq.inventory_log_orphans) <> 282352 THEN RAISE EXCEPTION 'inventory_log accounting broken'; END IF;
  IF (SELECT count(*) FROM orders) <> 159384 OR (SELECT count(*) FROM customers) <> 40420 OR (SELECT count(*) FROM products) <> 4023
    THEN RAISE EXCEPTION 'orders/customers/products row counts changed'; END IF;

  -- the four criteria
  IF EXISTS (SELECT 1 FROM products WHERE stock_quantity < 0) THEN RAISE EXCEPTION 'negative stock exists'; END IF;
  IF EXISTS (SELECT 1 FROM v_stock_ledger_drift) THEN RAISE EXCEPTION 'stock disagrees with ledger'; END IF;
  IF (SELECT count(*) FROM monday_report('2026-11-25')) <> (SELECT count(*) FROM customers) THEN RAISE EXCEPTION 'report is missing customers'; END IF;

  -- report money ties back to the orders table, independently computed
  SELECT sum(total_spent) INTO a FROM monday_report('2026-11-25');
  SELECT sum(o.total_amount) INTO b FROM orders o JOIN customers c USING (customer_id)
   WHERE o.status IN ('completed','shipped') AND o.order_date < '2026-11-26';
  IF a <> b THEN RAISE EXCEPTION 'report total % <> orders total %', a, b; END IF;
  SELECT sum(m11+m10+m09+m08+m07+m06+m05+m04+m03+m02+m01+m00) INTO a FROM monday_report('2026-11-25');
  SELECT sum(o.total_amount) INTO b FROM orders o JOIN customers c USING (customer_id)
   WHERE o.status IN ('completed','shipped') AND o.order_date >= '2025-12-01' AND o.order_date < '2026-11-26';
  IF a <> b THEN RAISE EXCEPTION 'trailing-12 total % <> %', a, b; END IF;
  IF (SELECT max(running_total) FROM v_customer_running_total) <> (SELECT max(total_spent) FROM monday_report('2026-11-25'))
    THEN RAISE EXCEPTION 'running total does not end at total spent'; END IF;

  -- category rollup: top-level nodes must add up to every product; any depth
  IF (SELECT sum(products_total) FROM low_stock_rollup(10) WHERE depth = 0) <> (SELECT count(*) FROM products)
    THEN RAISE EXCEPTION 'category rollup does not cover all products'; END IF;
  IF EXISTS (SELECT 1 FROM categories c WHERE NOT EXISTS (SELECT 1 FROM v_category_tree t WHERE t.category_id = c.category_id))
    THEN RAISE EXCEPTION 'a category is unreachable from a root'; END IF;
  RAISE NOTICE 'ALL CHECKS PASSED';
END $$;
SELECT * FROM stock_integrity_status();
