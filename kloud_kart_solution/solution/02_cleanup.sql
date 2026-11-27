-- 02_cleanup.sql  (ONE-SHOT: run once, on a fresh load, after 01_audit.sql)
-- Rule: nothing is silently destroyed. Every row removed goes to a dq.* table,
-- every value changed is recorded in dq.repairs (old -> new, with the rule used).
-- Everything runs in a single transaction: all or nothing.
--\set ON_ERROR_STOP on
BEGIN;

CREATE SCHEMA dq;
COMMENT ON SCHEMA dq IS 'Data-quality evidence: quarantined rows and a log of every repaired value.';

CREATE TABLE dq.repairs (
  repair_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name  text NOT NULL, pk text NOT NULL, column_name text NOT NULL,
  old_value   text, new_value text, rule text NOT NULL,
  repaired_at timestamptz NOT NULL DEFAULT now());

-- ---------------------------------------------------------------- F05 ghost lines
CREATE TABLE dq.order_items_ghost AS
  SELECT * FROM order_items oi WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = oi.order_id);
DELETE FROM order_items oi WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = oi.order_id);

-- ---------------------------------------------------------------- F03 duplicate lines
-- A repeated identical line is treated as a defect ONLY if the order's total_amount
-- equals the lines with the copy removed. (38 orders where the total matches WITH both
-- lines are real double purchases and are left alone.)
CREATE TEMP TABLE ranked ON COMMIT DROP AS
  SELECT order_item_id, order_id, quantity, unit_price,
         row_number() OVER w rn, count(*) OVER w c
  FROM order_items WINDOW w AS (PARTITION BY order_id, product_id, quantity, unit_price ORDER BY order_item_id);
CREATE TEMP TABLE dup_orders ON COMMIT DROP AS
  SELECT o.order_id
  FROM (SELECT order_id,
               sum(quantity*unit_price)                          AS lines_total,
               coalesce(sum(quantity*unit_price) FILTER (WHERE rn > 1), 0) AS copies_total
        FROM ranked GROUP BY order_id
        HAVING bool_or(c > 1) AND NOT bool_or(unit_price IS NULL OR unit_price = 0)) t
  JOIN orders o USING (order_id)
  WHERE abs(o.total_amount - t.lines_total) >= 0.005                       -- total disagrees with all lines...
    AND abs(o.total_amount - (t.lines_total - t.copies_total)) < 0.005;    -- ...but agrees once copies are removed
CREATE TABLE dq.order_items_duplicate_copies AS
  SELECT oi.* FROM order_items oi JOIN ranked r USING (order_item_id)
  WHERE r.rn > 1 AND r.order_id IN (SELECT order_id FROM dup_orders);
DELETE FROM order_items WHERE order_item_id IN (SELECT order_item_id FROM dq.order_items_duplicate_copies);

-- ---------------------------------------------------------------- F10 impossible quantities
-- Estimated from the order's own total: (total - other lines) / unit price, minimum 1.
INSERT INTO dq.repairs (table_name, pk, column_name, old_value, new_value, rule)
SELECT 'order_items', oi.order_item_id::text, 'quantity', oi.quantity::text,
       greatest(1, round((o.total_amount - coalesce((SELECT sum(x.quantity*x.unit_price) FROM order_items x
              WHERE x.order_id = oi.order_id AND x.order_item_id <> oi.order_item_id), 0)) / oi.unit_price))::text,
       'quantity>=100 is a typo; estimated from order total (ESTIMATE, line-level only)'
FROM order_items oi JOIN orders o USING (order_id) WHERE oi.quantity >= 100;
UPDATE order_items oi SET quantity = r.new_value::int
FROM dq.repairs r WHERE r.table_name='order_items' AND r.column_name='quantity' AND r.pk = oi.order_item_id::text;

-- ---------------------------------------------------------------- F09 NULL / zero unit price
-- List price is used: on single-line orders the total equals qty x list price in 51 of 53 cases.
INSERT INTO dq.repairs (table_name, pk, column_name, old_value, new_value, rule)
SELECT 'order_items', oi.order_item_id::text, 'unit_price', oi.unit_price::text, p.price::text,
       'NULL/zero unit_price replaced by current list price'
FROM order_items oi JOIN products p USING (product_id) WHERE oi.unit_price IS NULL OR oi.unit_price = 0;
UPDATE order_items oi SET unit_price = p.price FROM products p
WHERE p.product_id = oi.product_id AND (oi.unit_price IS NULL OR oi.unit_price = 0);

-- ---------------------------------------------------------------- F08 order status
INSERT INTO dq.repairs (table_name, pk, column_name, old_value, new_value, rule)
SELECT 'orders', order_id::text, 'status', status,
       CASE lower(trim(status)) WHEN 'complete' THEN 'completed' WHEN 'canceled' THEN 'cancelled' ELSE lower(trim(status)) END,
       'trim, lower-case, complete->completed, canceled->cancelled'
FROM orders
WHERE status <> CASE lower(trim(status)) WHEN 'complete' THEN 'completed' WHEN 'canceled' THEN 'cancelled' ELSE lower(trim(status)) END;
UPDATE orders SET status = CASE lower(trim(status)) WHEN 'complete' THEN 'completed' WHEN 'canceled' THEN 'cancelled' ELSE lower(trim(status)) END
WHERE status <> CASE lower(trim(status)) WHEN 'complete' THEN 'completed' WHEN 'canceled' THEN 'cancelled' ELSE lower(trim(status)) END;

-- ---------------------------------------------------------------- F14 customers
INSERT INTO dq.repairs (table_name, pk, column_name, old_value, new_value, rule)
SELECT 'customers', customer_id::text, 'full_name', full_name, initcap(regexp_replace(trim(full_name), '\s+', ' ', 'g')), 'trim, single spaces, Title Case'
FROM customers WHERE full_name <> initcap(regexp_replace(trim(full_name), '\s+', ' ', 'g'));
INSERT INTO dq.repairs (table_name, pk, column_name, old_value, new_value, rule)
SELECT 'customers', customer_id::text, 'phone', phone, '+233' || right(regexp_replace(phone, '\D', '', 'g'), 9), 'digits only, last 9 digits, +233 prefix'
FROM customers WHERE phone <> '+233' || right(regexp_replace(phone, '\D', '', 'g'), 9);
INSERT INTO dq.repairs (table_name, pk, column_name, old_value, new_value, rule)
SELECT 'customers', customer_id::text, 'city', city, initcap(trim(city)), 'trim, Title Case' FROM customers WHERE city <> initcap(trim(city));
UPDATE customers SET full_name = initcap(regexp_replace(trim(full_name), '\s+', ' ', 'g')),
                     phone     = '+233' || right(regexp_replace(phone, '\D', '', 'g'), 9),
                     city      = initcap(trim(city));

-- ---------------------------------------------------------------- F11 category tree
-- 9001<->9002 form a cycle no root can reach; 9003 points at a parent that does not exist.
-- No products use them, so they are promoted to roots (nothing deleted, nothing guessed).
INSERT INTO dq.repairs (table_name, pk, column_name, old_value, new_value, rule)
VALUES ('categories','9002','parent_id','9001',NULL,'break cycle 9001<->9002: promote 9002 to a root'),
       ('categories','9003','parent_id','8999',NULL,'parent 8999 does not exist: promote 9003 to a root');
UPDATE categories SET parent_id = NULL WHERE category_id IN (9002, 9003);

-- Decision agreed with the client's analyst: products with no category go to one visible bucket.
INSERT INTO categories (category_id, category_name, parent_id)
SELECT coalesce(max(category_id), 0) + 1, 'Uncategorised', NULL FROM categories;
INSERT INTO dq.repairs (table_name, pk, column_name, old_value, new_value, rule)
SELECT 'products', product_id::text, 'category_id', NULL, (SELECT category_id::text FROM categories WHERE category_name='Uncategorised'),
       'no category -> Uncategorised bucket (reviewed by hand later)' FROM products WHERE category_id IS NULL;
UPDATE products SET category_id = (SELECT category_id FROM categories WHERE category_name='Uncategorised') WHERE category_id IS NULL;

-- ---------------------------------------------------------------- F07 log rows for products that do not exist
CREATE TABLE dq.inventory_log_orphans AS
  SELECT * FROM inventory_log l WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = l.product_id);
DELETE FROM inventory_log l WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = l.product_id);

-- ---------------------------------------------------------------- F01/F02/F15 stock vs ledger
-- Unknown physical truth: we do NOT guess. We keep stock_quantity as the working number, write one
-- labelled 'reconciliation' row per drifted product so ledger = stock from today, and keep the evidence.
CREATE TABLE dq.stock_cutover AS
SELECT p.product_id, p.stock_quantity AS stock_before, coalesce(sum(l.change_qty),0)::int AS ledger_before,
       (p.stock_quantity - coalesce(sum(l.change_qty),0))::int AS drift,
       bool_or(l.note = 'recount, not applied') AS had_unapplied_recount,
       p.stock_quantity < 0 AS was_negative
FROM products p LEFT JOIN inventory_log l USING (product_id)
GROUP BY p.product_id, p.stock_quantity
HAVING p.stock_quantity - coalesce(sum(l.change_qty),0) <> 0 OR p.stock_quantity < 0;

INSERT INTO inventory_log (log_id, product_id, change_qty, reason, created_at, note)
SELECT (SELECT max(log_id) FROM inventory_log) + row_number() OVER (ORDER BY product_id), product_id, drift, 'reconciliation', now(),
       CASE WHEN had_unapplied_recount THEN 'cutover: stock vs ledger drift; an unapplied recount exists; physical count needed'
            ELSE 'cutover: stock vs ledger drift, cause unknown; physical count needed' END
FROM dq.stock_cutover WHERE drift <> 0;

INSERT INTO inventory_log (log_id, product_id, change_qty, reason, created_at, note)
SELECT (SELECT max(log_id) FROM inventory_log) + row_number() OVER (ORDER BY product_id), product_id, -stock_before, 'correction', now(),
       'cutover: was oversold, floored to zero; those units never existed'
FROM dq.stock_cutover WHERE stock_before < 0;
UPDATE products SET stock_quantity = 0 WHERE stock_quantity < 0;

COMMIT;
