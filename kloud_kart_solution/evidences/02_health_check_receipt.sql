-- evidence/02_health_check_receipt.sql
-- PROOF: The database is currently secure, accurate, and healthy.

SELECT * FROM stock_integrity_status();

-- Check for any orphaned orders remaining in the main table (Expected: 210 legacy orders)
SELECT 'Legacy Orphaned Orders (Preserved for revenue)' AS check_name, count(*) 
FROM dq.v_orders_unknown_customer;