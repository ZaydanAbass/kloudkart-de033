import os
import psycopg2
from concurrent.futures import ThreadPoolExecutor

# Try to load the .env file so we use the same config as Docker/shell scripts
try:
    from dotenv import load_dotenv
    load_dotenv()
except ImportError:
    pass # If python-dotenv isn't installed, it will fall back to default values

# Construct the DSN from environment variables, falling back to the .env defaults
DB_HOST = os.getenv("DB_HOST", "localhost")
# Note: If running from Windows/WSL to Docker, the host must be 'localhost' and the port the EXPOSED_PORT
DB_PORT = os.getenv("EXPOSED_PORT", "5441") 
DB_NAME = os.getenv("DB_NAME", "deo3") # Or "deos" if that's what you set
DB_USER = os.getenv("DB_USER", "admin")
DB_PASS = os.getenv("DB_PASSWORD", "secretpassword")

# If DB_HOST is 'db' (the Docker internal name), but we are running Python from WSL/Windows, 
# we need to connect via localhost.
if DB_HOST == "db":
    DB_HOST = "localhost"

DSN = f"dbname={DB_NAME} user={DB_USER} password={DB_PASS} host={DB_HOST} port={DB_PORT}"
def q(sql, args=None, fetch=True, commit=True):
    c = psycopg2.connect(DSN); cur = c.cursor()
    try:
        cur.execute(sql, args)
        r = cur.fetchall() if fetch else None
        if commit: c.commit()
        return r
    finally: c.close()

# 1. deadlock test: orders listing the same two products in opposite order, hammered concurrently
q("UPDATE products SET stock_quantity=100000 WHERE product_id IN (5010,5011)", fetch=False)
q("INSERT INTO inventory_log(product_id,change_qty,reason,note) SELECT product_id, 100000-stock_before, 'correction','test' FROM (SELECT 5010 product_id, 0 stock_before) x WHERE false", fetch=False)
errs = []
def worker(order):
    c = psycopg2.connect(DSN); cur = c.cursor()
    import json
    items = json.dumps([{"product_id": p, "quantity": 1} for p in order])
    for _ in range(150):
        try: cur.execute("SELECT place_order(100001, %s::jsonb)", (items,)); c.commit()
        except psycopg2.Error as e: c.rollback(); errs.append(e.pgcode)
    c.close()
with ThreadPoolExecutor(8) as ex:
    list(ex.map(worker, [[5010,5011],[5011,5010]]*4))
print("1. opposite-order multi-item orders: 1200 attempts, errors =", len(errs), set(errs) or "none (no deadlocks)")

# 2. all-or-nothing: second item out of stock must undo the first
q("UPDATE products SET stock_quantity=5 WHERE product_id=5020", fetch=False)
q("UPDATE products SET stock_quantity=0 WHERE product_id=5021", fetch=False)
before = q("SELECT stock_quantity FROM products WHERE product_id IN (5020,5021) ORDER BY 1")
n_orders = q("SELECT count(*) FROM orders")[0][0]
try: q("SELECT place_order(100001, '[{\"product_id\":5020,\"quantity\":2},{\"product_id\":5021,\"quantity\":1}]'::jsonb)")
except psycopg2.Error as e: code = e.pgcode
after = q("SELECT stock_quantity FROM products WHERE product_id IN (5020,5021) ORDER BY 1")
print("2. multi-item with one short item: error", code, "| stock unchanged:", before == after, "| orders unchanged:", n_orders == q("SELECT count(*) FROM orders")[0][0])

# 3. cancel returns exactly what was taken; old pending orders return nothing; non-pending refuse
q("UPDATE products SET stock_quantity=10 WHERE product_id=5030", fetch=False)
oid = q("SELECT place_order(100001, 5030, 4)")[0][0]
s1 = q("SELECT stock_quantity FROM products WHERE product_id=5030")[0][0]
q("SELECT cancel_order(%s)", (oid,))
s2 = q("SELECT stock_quantity FROM products WHERE product_id=5030")[0][0]
print(f"3a. stock 10 -> order 4 -> {s1} -> cancel -> {s2}")
old_pending = q("SELECT order_id FROM orders WHERE status='pending' AND order_id<659385 LIMIT 1")[0][0]
st_before = q("SELECT sum(stock_quantity) FROM products")[0][0]
q("SELECT cancel_order(%s)", (old_pending,))
print("3b. cancelling a historical pending order changes total stock by", q("SELECT sum(stock_quantity) FROM products")[0][0] - st_before)
done = q("SELECT order_id FROM orders WHERE status='completed' LIMIT 1")[0][0]
try: q("SELECT cancel_order(%s)", (done,))
except psycopg2.Error as e: print("3c. cancelling a completed order ->", e.pgcode)

# 4. bad input
for args, label in [((999999999, 5030, 1), "unknown customer"), ((100001, 99999999, 1), "unknown product"), ((100001, 5030, 0), "zero quantity")]:
    try: q("SELECT place_order(%s,%s,%s)", args)
    except psycopg2.Error as e: print("4.", label, "->", e.pgcode)

# 5. ledger is append-only
for sql in ["UPDATE inventory_log SET change_qty=0 WHERE log_id=(SELECT min(log_id) FROM inventory_log)", "DELETE FROM inventory_log WHERE log_id=(SELECT min(log_id) FROM inventory_log)", "TRUNCATE inventory_log"]:
    try: q(sql, fetch=False)
    except psycopg2.Error as e: print("5.", sql.split()[0], "->", e.pgcode)
# 6. stock can never go negative even by a direct UPDATE
try: q("UPDATE products SET stock_quantity=-1 WHERE product_id=5030", fetch=False)
except psycopg2.Error as e: print("6. direct UPDATE to -1 ->", e.pgcode, "(check constraint)")
