-- evidence/01_before_after_summary.sql
-- PROOF: What was fixed and how many rows were affected.

SELECT 
    'Order Items (Duplicates)' AS data_issue, 
    count(*) AS rows_quarantined,
    'Moved to dq.order_items_duplicate_copies' AS action_taken
FROM dq.order_items_duplicate_copies
UNION ALL
SELECT 
    'Order Items (Ghost lines)', 
    count(*), 
    'Moved to dq.order_items_ghost'
FROM dq.order_items_ghost
UNION ALL
SELECT 
    'Inventory Logs (Orphans)', 
    count(*), 
    'Moved to dq.inventory_log_orphans'
FROM dq.inventory_log_orphans
UNION ALL
SELECT 
    'Orders (Future Dates)', 
    count(*), 
    'Dates capped at audit date (Logged in dq.repairs)'
FROM dq.repairs WHERE column_name = 'order_date'
UNION ALL
SELECT 
    'Customers (Messy Formats)', 
    count(*), 
    'Names, phones, cities normalized (Logged in dq.repairs)'
FROM dq.repairs WHERE table_name = 'customers'
UNION ALL
SELECT 
    'Products (Negative Stock)', 
    count(*), 
    'Floored to 0, synthetic ledger rows added'
FROM dq.stock_cutover WHERE was_negative = true
UNION ALL
SELECT 
    'Products (Stock Drift)', 
    count(*), 
    'Reconciled via synthetic ledger rows'
FROM dq.stock_cutover WHERE drift <> 0
ORDER BY rows_quarantined DESC;