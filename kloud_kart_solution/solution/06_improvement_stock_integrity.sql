-- 06_improvement_stock_integrity.sql   (Deliverable 5: the improvement beyond the brief)
-- STOCK INTEGRITY MONITOR. The shipped data had 144 products (3.6%) whose stock count disagreed with their own
-- ledger, 40 of them because a recount was logged but never applied. Nobody noticed because nothing could show it.
-- This view is the alarm: it must be EMPTY. Anything that appears is a stock change that bypassed the ledger.
-- (Deliberately a monitor, not a hard block: DBAs and test harnesses legitimately set stock directly.)
CREATE OR REPLACE VIEW v_stock_ledger_drift AS
SELECT p.product_id, p.product_name, p.stock_quantity,
       coalesce(sum(l.change_qty), 0)::int                    AS ledger_balance,
       p.stock_quantity - coalesce(sum(l.change_qty), 0)::int AS drift,
       max(l.created_at)                                      AS last_movement
FROM products p LEFT JOIN inventory_log l USING (product_id)
GROUP BY p.product_id
HAVING p.stock_quantity <> coalesce(sum(l.change_qty), 0);

-- One-line health check for a daily job or a dashboard tile.
CREATE OR REPLACE FUNCTION stock_integrity_status()
RETURNS TABLE (check_name text, problems bigint, detail text) LANGUAGE sql STABLE AS $$
  SELECT 'stock vs ledger drift', count(*), coalesce('net ' || sum(drift) || ' units', 'ok') FROM v_stock_ledger_drift
  UNION ALL
  SELECT 'negative stock', count(*), 'must be 0 (also enforced by a CHECK)' FROM products WHERE stock_quantity < 0
  UNION ALL
  SELECT 'orders with unknown customer (legacy)', count(*), 'see dq.v_orders_unknown_customer' FROM dq.v_orders_unknown_customer;
$$;
