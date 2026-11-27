SELECT table_name, column_name, rule, count(*) as rows_fixed
FROM dq.repairs
GROUP BY table_name, column_name, rule
ORDER BY rows_fixed DESC;

SELECT 'Ghost Order Items' as quarantine_table, count(*) FROM dq.order_items_ghost
UNION ALL
SELECT 'Duplicate Order Items', count(*) FROM dq.order_items_duplicate_copies
UNION ALL
SELECT 'Orphaned Inventory Logs', count(*) FROM dq.inventory_log_orphans;

SELECT 
    (SELECT sum(total_spent) FROM monday_report('2026-11-25')) AS report_total,
    (SELECT sum(total_amount) FROM orders WHERE status IN ('completed','shipped') AND order_date < '2026-11-26') AS orders_total;

    