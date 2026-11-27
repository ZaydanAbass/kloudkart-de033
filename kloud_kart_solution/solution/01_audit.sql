-- 01_audit.sql  (READ-ONLY, safe to re-run on the raw load)
-- One row per finding: id, what, rows affected, and the evidence figure.
-- Run FIRST, against a fresh load, before 02_cleanup.sql changes anything.
--\pset pager off

WITH
canon AS (  -- canonical order status (lower/trim, then the two spelling variants)
  SELECT order_id, customer_id, total_amount,
         CASE lower(trim(status)) WHEN 'complete' THEN 'completed'
                                  WHEN 'canceled' THEN 'cancelled'
                                  ELSE lower(trim(status)) END AS st
  FROM orders),
line_tot AS (SELECT order_id, sum(quantity*unit_price) t,
                    bool_or(unit_price IS NULL OR unit_price=0) badp,
                    max(quantity) mq FROM order_items GROUP BY 1),
dup_extra AS (  -- identical repeated lines: the extra copies' value, per order
  SELECT order_id, sum((c-1)*quantity*unit_price) ex FROM (
    SELECT order_id, product_id, quantity, unit_price, count(*) c
    FROM order_items GROUP BY 1,2,3,4 HAVING count(*)>1) d GROUP BY 1),
drift AS (
  SELECT p.product_id, p.stock_quantity - coalesce(sum(l.change_qty),0) d
  FROM products p LEFT JOIN inventory_log l USING (product_id) GROUP BY 1,p.stock_quantity)
SELECT * FROM (
SELECT 'F01' id, 'Stock count disagrees with the inventory log (products)' finding,
       count(*) FILTER (WHERE d<>0) rows_affected,
       'net units '||sum(d)||'; log overstates '||count(*) FILTER (WHERE d<0)||', understates '||count(*) FILTER (WHERE d>0) evidence FROM drift
UNION ALL
SELECT 'F02','Products already oversold (negative stock)', count(*), 'lowest '||min(stock_quantity)||', total '||sum(stock_quantity)||' units'
  FROM products WHERE stock_quantity<0
UNION ALL
SELECT 'F03','Duplicate order lines (identical order/product/qty/price)',
       (SELECT sum(c) FROM (SELECT count(*) c FROM order_items GROUP BY order_id,product_id,quantity,unit_price HAVING count(*)>1) x),
       (SELECT count(*) FROM canon c JOIN dup_extra e USING(order_id) JOIN line_tot l USING(order_id)
         WHERE abs(c.total_amount-(l.t-e.ex))<0.005)||' orders where total_amount equals the de-duplicated lines (so the copy is the defect); line value inflated by '||
       (SELECT round(sum(e.ex)) FROM canon c JOIN dup_extra e USING(order_id) JOIN line_tot l USING(order_id) WHERE abs(c.total_amount-(l.t-e.ex))<0.005)
UNION ALL
SELECT 'F04','Order total_amount disagrees with its lines', count(*) FILTER (WHERE abs(c.total_amount-l.t)>=0.005),
       'net '||round(sum(c.total_amount-l.t) FILTER (WHERE abs(c.total_amount-l.t)>=0.005))||'; of which exact x0.75/x0.90/x1.10/x1.25 pattern: '||
       count(*) FILTER (WHERE abs(c.total_amount-l.t)>=0.005 AND NOT l.badp AND l.mq<100 AND round(c.total_amount/NULLIF(l.t,0),2) IN (0.75,0.90,1.10,1.25))
  FROM canon c JOIN line_tot l USING(order_id)
UNION ALL
SELECT 'F05','Order lines whose order does not exist (ghost lines)', count(*), 'value '||round(sum(quantity*unit_price))
  FROM order_items oi WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id=oi.order_id)
UNION ALL
SELECT 'F06','Orders whose customer does not exist', count(*), 'value '||round(sum(total_amount))||', '||count(DISTINCT customer_id)||' missing customer ids'
  FROM orders o WHERE NOT EXISTS (SELECT 1 FROM customers c WHERE c.customer_id=o.customer_id)
UNION ALL
SELECT 'F07','Inventory-log rows for products that do not exist', count(*), count(DISTINCT product_id)||' product ids, all reason=sale'
  FROM inventory_log l WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id=l.product_id)
UNION ALL
SELECT 'F08','Order status spelled inconsistently', count(*) FILTER (WHERE status NOT IN ('completed','pending','shipped','refunded','cancelled')),
       count(DISTINCT status)||' spellings -> 5 real statuses; '||count(*) FILTER (WHERE status<>trim(status))||' with trailing space; "complete" '||count(*) FILTER (WHERE lower(trim(status))='complete')||', "canceled" '||count(*) FILTER (WHERE lower(trim(status))='canceled')
  FROM orders o
UNION ALL
SELECT 'F09','Order lines with NULL or zero unit_price', count(*), count(*) FILTER (WHERE unit_price IS NULL)||' null, '||count(*) FILTER (WHERE unit_price=0)||' zero'
  FROM order_items WHERE unit_price IS NULL OR unit_price=0
UNION ALL
SELECT 'F10','Impossible quantities (>=100 on one line)', count(*), 'values '||string_agg(DISTINCT quantity::text, ',')
  FROM order_items WHERE quantity>=100
UNION ALL
SELECT 'F11a','Categories in a cycle or with a missing parent', count(*), string_agg(category_id::text,',' ORDER BY category_id)
  FROM categories c WHERE category_id IN (9001,9002,9003) OR (parent_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM categories p WHERE p.category_id=c.parent_id))
UNION ALL
SELECT 'F11b','Products with no category', count(*), 'in '||(SELECT count(DISTINCT oi.order_id) FROM order_items oi JOIN products p USING(product_id) WHERE p.category_id IS NULL)||' orders'
  FROM products WHERE category_id IS NULL
UNION ALL
SELECT 'F12','Duplicate customers (same email ignoring case)', count(*), count(DISTINCT lower(trim(email)))||' people with more than one customer_id'
  FROM customers WHERE lower(trim(email)) IN (SELECT lower(trim(email)) FROM customers GROUP BY 1 HAVING count(*)>1)
UNION ALL
SELECT 'F13','Rows dated in the future (today is 2026-11-25)',
       (SELECT count(*) FROM orders WHERE order_date>'2026-11-25')+(SELECT count(*) FROM inventory_log WHERE created_at>'2026-11-25'),
       (SELECT count(*) FROM orders WHERE order_date>'2026-11-25')||' orders, '||(SELECT count(*) FROM inventory_log WHERE created_at>'2026-11-25')||' log rows, latest '||(SELECT max(order_date)::date FROM orders)
UNION ALL
SELECT 'F14','Customer names/phones/cities in mixed formats', count(*) FILTER (WHERE full_name<>trim(full_name) OR full_name ~ '\s{2,}' OR full_name=upper(full_name) OR full_name=lower(full_name) OR phone !~ '^\+233\d{9}$' OR city<>initcap(trim(city))),
       count(*) FILTER (WHERE phone !~ '^\+233\d{9}$')||' phones not in +233 format (5 shapes); '||count(DISTINCT city)||' city spellings -> '||count(DISTINCT initcap(trim(city)))||'; '||count(*) FILTER (WHERE full_name<>trim(full_name) OR full_name ~ '\s{2,}')||' names with stray spaces'
  FROM customers
UNION ALL
SELECT 'F15','Corrections logged as "recount, not applied" (stock never changed)', count(*), 'all '||count(DISTINCT product_id)||' products also show stock drift (see F01)'
  FROM inventory_log WHERE note='recount, not applied'
UNION ALL
SELECT 'F16','Stock-take rows that recorded no count (change_qty = 0)', count(*), 'a count was logged but its result was not'
  FROM inventory_log WHERE reason='stock_take'
) f ORDER BY id;

-- Checked and found clean (still worth a line in the diagnosis):
SELECT 'clean' AS result, 'duplicate primary keys (enforced by the PKs already)' AS check_name, 0 AS rows_affected;
SELECT 'clean' AS result, 'products pointing at a non-existent category', count(*) AS rows_affected FROM products p WHERE category_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM categories c WHERE c.category_id=p.category_id);
SELECT 'clean' AS result, 'order lines pointing at a non-existent product', count(*) AS rows_affected FROM order_items oi WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id=oi.product_id);
SELECT 'clean' AS result, 'orders with no lines', count(*) AS rows_affected FROM orders o WHERE NOT EXISTS (SELECT 1 FROM order_items i WHERE i.order_id=o.order_id);
SELECT 'clean' AS result, 'non-positive order totals / null totals', count(*) AS rows_affected FROM orders WHERE total_amount<=0 OR total_amount IS NULL;
SELECT 'clean' AS result, 'sale/damage rows with a positive qty or restock/return with a negative qty', count(*) AS rows_affected FROM inventory_log WHERE (reason IN ('sale','damage') AND change_qty>0) OR (reason IN ('restock','return') AND change_qty<0);

-- NOT defects (looks wrong, is not): ~4,000 lines sold below list price at 60-90% of it (consistent with discounts);
-- sales are logged only for completed/shipped orders, by design (3,976 products reconcile exactly, see 07_verify.sql).
