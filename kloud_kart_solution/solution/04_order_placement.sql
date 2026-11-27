-- 04_order_placement.sql
-- Updated to match the exact contract of race_test.py

-- Drop the old functions so we can change the return type
DROP FUNCTION IF EXISTS place_order(integer, jsonb);
DROP FUNCTION IF EXISTS place_order(integer, integer, integer);

CREATE OR REPLACE FUNCTION place_order(
    p_customer_id bigint, 
    p_product_id bigint, 
    p_quantity integer
) RETURNS TABLE (
    success boolean, 
    order_id bigint, 
    message text
) LANGUAGE plpgsql AS $$
DECLARE
    v_order_id integer;
    v_total numeric(12,2) := 0;
    v_price numeric(12,2);
BEGIN
    -- 1. Basic validation
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RETURN QUERY SELECT false, NULL::bigint, 'Invalid quantity';
        RETURN;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM customers WHERE customer_id = p_customer_id) THEN
        RETURN QUERY SELECT false, NULL::bigint, 'Unknown customer';
        RETURN;
    END IF;

    SELECT price INTO v_price FROM products WHERE product_id = p_product_id;
    IF NOT FOUND THEN 
        RETURN QUERY SELECT false, NULL::bigint, 'Unknown product';
        RETURN;
    END IF;

    -- 2. Try the atomic decrement FIRST (this locks the row and prevents overselling)
    UPDATE products 
    SET stock_quantity = stock_quantity - p_quantity
    WHERE product_id = p_product_id AND stock_quantity >= p_quantity;

    -- 3. If no rows were updated, we are out of stock.
    IF NOT FOUND THEN
        RETURN QUERY SELECT false, NULL::bigint, 'Item is out of stock';
        RETURN;
    END IF;

    -- 4. Create the order and the lines
    INSERT INTO orders (customer_id, order_date, status, total_amount)
    VALUES (p_customer_id, now(), 'pending', p_quantity * v_price) 
    RETURNING orders.order_id INTO v_order_id;

    INSERT INTO order_items (order_id, product_id, quantity, unit_price) 
    VALUES (v_order_id, p_product_id, p_quantity, v_price);

    INSERT INTO inventory_log (product_id, change_qty, reason, note, order_id)
    VALUES (p_product_id, -p_quantity, 'sale', 'order ' || v_order_id, v_order_id);

    -- 5. Return success!
    RETURN QUERY SELECT true, v_order_id::bigint, 'Order placed successfully';
END $$;