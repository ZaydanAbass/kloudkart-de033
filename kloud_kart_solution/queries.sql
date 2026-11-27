SELECT COUNT(*) AS products,
       SUM(stock_quantity) AS units,
       COUNT(*) FILTER (WHERE stock_quantity < 0) AS zero_or_negative,
       sum(stock_quantity) FILTER (WHERE stock_quantity < 0) AS negative
FROM products;

WITH 
-- 1. Find the exact duplicates
duplicate_lines AS (
    SELECT 
        order_id, 
        product_id, 
        quantity, 
        unit_price, 
        COUNT(*) as dup_count
    FROM order_items
    GROUP BY order_id, product_id, quantity, unit_price
    HAVING COUNT(*) > 1
),

-- 2. Calculate the "extra" inflated amount caused by the duplicates
-- (e.g., if a line appears 3 times, the 'extra' is 2 * quantity * unit_price)
duplicate_extra_amount AS (
    SELECT 
        order_id,
        SUM((dup_count - 1) * quantity * unit_price) AS extra_amount
    FROM duplicate_lines
    GROUP BY order_id
),

-- 3. Get the actual total of the order as it currently exists in the DB
current_order_totals AS (
    SELECT 
        order_id, 
        SUM(quantity * unit_price) AS actual_total
    FROM order_items
    GROUP BY order_id
)

-- 4. Final Output joining it all together
SELECT 
    'F03' AS check_code,
    'Duplicate order lines (identical order/product/qty/price)' AS check_description,
    
    -- A: Count of duplicated lines
    (SELECT SUM(dup_count) FROM duplicate_lines) AS total_duplicate_lines,
    
    -- B: Count of orders affected by duplicates
    (SELECT COUNT(DISTINCT order_id) FROM duplicate_lines) AS affected_orders_count,
    
    -- C: Sum of the extra amount (the "phantom" revenue)
    (SELECT SUM(extra_amount) FROM duplicate_extra_amount) AS total_inflated_amount;



SELECT 
    'F05', 
    'Order lines whose order does not exist (ghost lines)', 
    count(*), 
    round(sum(quantity*unit_price)) 
FROM order_items oi 
WHERE NOT EXISTS (
    SELECT 1 
    FROM orders o 
    WHERE o.order_id = oi.order_id
);


SELECT 
    oi.order_id,
    COUNT(*) AS number_of_bad_lines,
    STRING_AGG(DISTINCT oi.quantity::text, ', ' ORDER BY oi.quantity::text) AS quantities_found,
    SUM(oi.quantity) AS total_impossible_units
FROM 
    order_items oi
WHERE 
    oi.quantity >= 100
GROUP BY 
    oi.order_id
ORDER BY 
    total_impossible_units DESC;


WITH OrphanedOrders AS (
    SELECT 
        o.order_id,
        o.customer_id,
        o.total_amount
    FROM 
        orders o
    WHERE 
        NOT EXISTS (
            SELECT 1 
            FROM customers c 
            WHERE c.customer_id = o.customer_id
        )
)
SELECT 
    'F06' AS check_code,
    'Orders whose customer does not exist' AS check_description,
    
    -- 1. Total count of orphaned orders
    COUNT(*) AS orphaned_order_count,
    
    -- 2. Total financial impact (rounded to whole numbers)
    ROUND(SUM(total_amount)) AS total_orphaned_value,
    
    -- 3. How many unique missing customer IDs are causing this?
    COUNT(DISTINCT customer_id) AS unique_missing_customer_ids
    
FROM 
    OrphanedOrders;



WITH inventory_log_calc AS (
    SELECT 
        product_id,
        SUM(change_qty) AS calculated_log_qty  -- <--- Replace 'quantity' with your actual column name
    FROM 
        inventory_log
    GROUP BY 
        product_id
),
drift AS (
    SELECT 
        p.product_id,
        p.stock_quantity AS current_stock,
        COALESCE(l.calculated_log_qty, 0) AS log_qty,
        -- If physical stock is 10, and log says 12, d = -2
        (p.stock_quantity - COALESCE(l.calculated_log_qty, 0)) AS d
    FROM 
        products p
    LEFT JOIN 
        inventory_log_calc l ON p.product_id = l.product_id
)
SELECT 
    'F01' AS id, 
    'Stock count disagrees with the inventory log (products)' AS finding,
    COUNT(*) FILTER (WHERE d <> 0) AS rows_affected,
    'net units ' || COALESCE(SUM(d), 0) || '; log overstates ' || 
        COUNT(*) FILTER (WHERE d < 0) || ', understates ' || 
        COUNT(*) FILTER (WHERE d > 0) AS evidence 
FROM 
    drift;

--LOG OF EVERY FIX
SELECT * FROM dq.repairs;

SELECT COUNT(*) FROM dq.order_items_ghost;

--LOG OF ORDERS WITH FIXED STATUSES
SELECT * FROM dq.repairs WHERE table_name = 'orders' AND column_name = 'status';