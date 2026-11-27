-- 05_reports.sql   (re-runnable)
-- Definitions that are ASSUMPTIONS (the brief left them open) are marked [A#] and listed in the decisions write-up.
--  [A1] "Spent" counts orders that are completed or shipped. Pending, cancelled and refunded orders are money
--       that is not (or no longer) earned, so they are excluded.
--  [A2] Money is orders.total_amount (what the customer was charged), never a re-sum of lines: the lines carried
--       duplicates and bad prices, and total_amount is what checkout recorded.
--  [A3] "Trailing 12 months" = the 12 calendar months ending with the month of the as-of date.
--  [A4] Low stock = stock_quantity <= threshold (default 10), and out of stock (= 0) is shown separately.
--\set ON_ERROR_STOP on

-- ============ 1. THE MONDAY REPORT: one row per customer, one pass over orders ============
CREATE OR REPLACE FUNCTION monday_report(p_as_of date DEFAULT current_date)
RETURNS TABLE (customer_id integer, full_name text, order_count bigint, total_spent numeric(14,2),
               spend_rank bigint, top_100 boolean,
               m11 numeric(14,2), m10 numeric(14,2), m09 numeric(14,2), m08 numeric(14,2), m07 numeric(14,2), m06 numeric(14,2),
               m05 numeric(14,2), m04 numeric(14,2), m03 numeric(14,2), m02 numeric(14,2), m01 numeric(14,2), m00 numeric(14,2))
LANGUAGE sql STABLE AS $$
  WITH p AS (SELECT date_trunc('month', p_as_of)::timestamp AS m0, (p_as_of + 1)::timestamp AS upto),
  spend AS (   -- one scan: orders that count as spend, up to the end of the as-of day
    SELECT o.customer_id, o.order_date, o.total_amount
    FROM orders o, p
    WHERE o.status IN ('completed','shipped') AND o.order_date < p.upto),
  agg AS (
    SELECT s.customer_id, count(*) AS n, sum(s.total_amount) AS total,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '11 months' AND s.order_date < p.m0 - interval '10 months') AS m11,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '10 months' AND s.order_date < p.m0 - interval '9 months')  AS m10,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '9 months'  AND s.order_date < p.m0 - interval '8 months')  AS m09,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '8 months'  AND s.order_date < p.m0 - interval '7 months')  AS m08,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '7 months'  AND s.order_date < p.m0 - interval '6 months')  AS m07,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '6 months'  AND s.order_date < p.m0 - interval '5 months')  AS m06,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '5 months'  AND s.order_date < p.m0 - interval '4 months')  AS m05,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '4 months'  AND s.order_date < p.m0 - interval '3 months')  AS m04,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '3 months'  AND s.order_date < p.m0 - interval '2 months')  AS m03,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '2 months'  AND s.order_date < p.m0 - interval '1 month')   AS m02,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0 - interval '1 month'   AND s.order_date < p.m0)                        AS m01,
      sum(s.total_amount) FILTER (WHERE s.order_date >= p.m0)                                                                        AS m00
    FROM spend s, p GROUP BY s.customer_id)
  SELECT c.customer_id, c.full_name, coalesce(a.n,0), coalesce(a.total,0)::numeric(14,2),
         rank() OVER (ORDER BY coalesce(a.total,0) DESC),
         (coalesce(a.total,0) > 0 AND rank() OVER (ORDER BY coalesce(a.total,0) DESC) <= 100),
         coalesce(a.m11,0), coalesce(a.m10,0), coalesce(a.m09,0), coalesce(a.m08,0), coalesce(a.m07,0), coalesce(a.m06,0),
         coalesce(a.m05,0), coalesce(a.m04,0), coalesce(a.m03,0), coalesce(a.m02,0), coalesce(a.m01,0), coalesce(a.m00,0)
  FROM customers c LEFT JOIN agg a USING (customer_id)   -- LEFT JOIN: every customer appears, even with no spend
  ORDER BY 5, 1;
$$;
COMMENT ON FUNCTION monday_report(date) IS 'Weekly customer spend report. Columns m11..m00 = monthly spend, oldest to the as-of month. spend_rank uses RANK (ties share a rank, so top_100 can exceed 100 rows on an exact tie).';

-- The top 100 on its own, for the Monday meeting
CREATE OR REPLACE FUNCTION monday_top_100(p_as_of date DEFAULT current_date)
RETURNS TABLE (spend_rank bigint, customer_id integer, full_name text, order_count bigint, total_spent numeric(14,2))
LANGUAGE sql STABLE AS $$
  SELECT r.spend_rank, r.customer_id, r.full_name, r.order_count, r.total_spent FROM monday_report(p_as_of) r WHERE r.top_100 ORDER BY 1, 2;
$$;

-- ============ 2. RUNNING TOTAL per customer (what Adwoa tracks by hand) ============
CREATE OR REPLACE VIEW v_customer_running_total AS
SELECT o.customer_id, c.full_name, o.order_id, o.order_date, o.total_amount,
       row_number() OVER w AS order_number,
       sum(o.total_amount) OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_total
FROM orders o JOIN customers c USING (customer_id)
WHERE o.status IN ('completed','shipped')
WINDOW w AS (PARTITION BY o.customer_id ORDER BY o.order_date, o.order_id);

-- ============ 3. CATEGORY TREE: any depth, no hard-coded levels ============
CREATE OR REPLACE VIEW v_category_tree AS
WITH RECURSIVE t AS (
  SELECT category_id, parent_id, category_name, 0 AS depth, category_name::text AS path, ARRAY[category_id] AS visited
  FROM categories WHERE parent_id IS NULL
  UNION ALL
  SELECT c.category_id, c.parent_id, c.category_name, t.depth + 1, t.path || ' > ' || c.category_name, t.visited || c.category_id
  FROM categories c JOIN t ON c.parent_id = t.category_id
  WHERE NOT c.category_id = ALL (t.visited))          -- a cycle can never make this loop forever
SELECT category_id, parent_id, category_name, depth, path FROM t;

CREATE OR REPLACE VIEW v_category_closure AS            -- every (ancestor, descendant) pair, including itself
WITH RECURSIVE c AS (
  SELECT category_id AS ancestor_id, category_id AS descendant_id, ARRAY[category_id] AS visited FROM categories
  UNION ALL
  SELECT c.ancestor_id, k.category_id, c.visited || k.category_id
  FROM c JOIN categories k ON k.parent_id = c.descendant_id
  WHERE NOT k.category_id = ALL (c.visited))
SELECT ancestor_id, descendant_id FROM c;

CREATE OR REPLACE FUNCTION low_stock_rollup(p_threshold integer DEFAULT 10)
RETURNS TABLE (category_id integer, category_path text, depth integer, products_total bigint,
               low_stock_products bigint, out_of_stock_products bigint, units_on_hand bigint)
LANGUAGE sql STABLE AS $$
  SELECT t.category_id, t.path, t.depth, count(p.product_id),
         count(p.product_id) FILTER (WHERE p.stock_quantity <= p_threshold),
         count(p.product_id) FILTER (WHERE p.stock_quantity = 0),
         coalesce(sum(p.stock_quantity), 0)::bigint
  FROM v_category_tree t
  JOIN v_category_closure cl ON cl.ancestor_id = t.category_id
  LEFT JOIN products p ON p.category_id = cl.descendant_id
  GROUP BY t.category_id, t.path, t.depth
  ORDER BY t.path;
$$;

-- ============ 4. AUDIT TRAIL: every stock movement for a product, with a running balance ============
-- An auditor can walk any product from its first movement to today. Rows with an order_id link to the order
-- that caused them (new-system orders); the historical log has no such link, which is stated in the memo.
CREATE OR REPLACE VIEW v_stock_audit_trail AS
SELECT l.product_id, l.log_id, l.created_at, l.reason, l.change_qty,
       sum(l.change_qty) OVER (PARTITION BY l.product_id ORDER BY l.created_at, l.log_id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_balance,
       l.order_id, l.note
FROM inventory_log l;
COMMENT ON VIEW v_stock_audit_trail IS 'Walk it per product: SELECT * FROM v_stock_audit_trail WHERE product_id = 5001 ORDER BY created_at, log_id. Final running_balance = products.stock_quantity.';
