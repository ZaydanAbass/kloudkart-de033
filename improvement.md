# Improvement beyond the brief: Automated Stock Integrity Monitor

## The problem it solves

During the initial audit (`01_audit.sql`), we discovered that the physical stock count in the `products` table disagreed with the transactional history in the `inventory_log` for 144 products (F01). 

Even worse, 40 of these discrepancies happened because a warehouse employee logged a "recount" note, but the actual database number was never updated (F15). 

In a typical e-commerce environment, this is catastrophic. If the database thinks you have 5 units, but the shelf is empty, you will oversell. This leads to cancelled orders, refunded customers, and severe brand damage. Before this improvement, there was no way to know this drift was happening until it was too late.

## What I built

I built a permanent, database-level alarm called `v_stock_ledger_drift`. 

It is a SQL View that constantly compares the `stock_quantity` in the `products` table against the sum of all `change_qty` in the `inventory_log`. If they do not match perfectly, the product appears in this view.

I also built a companion function, `stock_integrity_status()`, which returns a simple 0 or 1 health check. 

Crucially, this is a **monitor, not a blocker**. If it was a hard database constraint, it would break test environments and legitimate manual database overrides. By making it a monitor, we allow developers to work, but we make it impossible for discrepancies to go unnoticed.

## What it is worth to the client

- **Prevents "Phantom Inventory":** Stops the client from selling products they don't physically have, preventing refunds and customer anger.
- **Catches Human Error Instantly:** If an employee forgets to apply a recount, the alarm catches it the moment the daily check runs, rather than at the end of the fiscal year.
- **Automates Auditing:** It replaces the need for a data analyst to manually compare two massive tables every morning. The database does it in milliseconds.
- **Plug-and-Play Integration:** The client doesn't need to write any new code. They simply point their existing BI dashboard (like Grafana or Metabase) at `stock_integrity_status()`. If the number is greater than 0, a red alert fires.

## What it cost

- **Development time:** Low. It is a single SQL View and a Function.
- **Compute overhead:** Extremely low. The view relies on the new `inventory_log_product_idx` index, meaning Postgres can calculate the ledger sum in milliseconds.
- **Storage:** Zero. A view stores no data; it calculates on the fly.
- **What it costs the client if ignored:** They will continue to oversell products, lose money on refunds, and have inaccurate inventory forecasting, which ties up capital in the wrong stock.