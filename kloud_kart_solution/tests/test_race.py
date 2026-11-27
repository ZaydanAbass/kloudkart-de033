"""
My stand-in for race_test.py (the real one was not in the upload; send it and I will adapt the SQL to it).
Test 1: two buyers fire at the LAST unit at the same instant -> exactly one wins, the other gets OUT_OF_STOCK.
Test 2: flash sale -> 400 orders on one product (stock 100) from 80 parallel connections.
Test 3 (contrast): a naive "check stock, then decrement" design under the same race, to show it oversells.
Run: python3 test_race.py   (uses database kk_test, a clone, because the real ledger is append-only)
"""
import threading, time, statistics, psycopg2, os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from dotenv import load_dotenv

# 1. Find the root directory and load the .env file
root_dir = Path(__file__).resolve().parent.parent.parent
env_path = root_dir / '.env'
load_dotenv(dotenv_path=env_path)

# 2. Get the connection details
DB_HOST = os.getenv("DB_HOST", "localhost")
if DB_HOST == "db": 
    DB_HOST = "localhost" # Fix for running from Windows/WSL

DB_PORT = os.getenv("EXPOSED_PORT", "5441")
DB_USER = os.getenv("DB_USER", "postgres")
DB_PASS = os.getenv("DB_PASSWORD", "postgres123")

# 3. IMPORTANT: Use the TEST_DB_NAME for the tests
DB_NAME = os.getenv("TEST_DB_NAME", "kk_test")

DSN = f"dbname={DB_NAME} user={DB_USER} password={DB_PASS} host={DB_HOST} port={DB_PORT}"


def conn():
    c = psycopg2.connect(DSN); c.autocommit = False; return c

_tl = threading.local()
def pooled():
    if not hasattr(_tl, "c"): _tl.c = conn()
    return _tl.c

def buy(customer, product, qty, barrier=None, fn="place_order"):
    c = pooled(); cur = c.cursor(); t0 = None
    try:
        if barrier: barrier.wait()
        t0 = time.perf_counter()
        cur.execute(f"SELECT {fn}(%s,%s,%s)", (customer, product, qty)); c.commit()
        return ("OK", time.perf_counter() - t0)
    except psycopg2.Error as e:
        c.rollback()
        return ("OUT_OF_STOCK" if e.pgcode == "KK001" else f"ERR {e.pgcode}", time.perf_counter() - t0)
    finally:
        pass

def set_stock(product, n):
    c = conn(); cur = c.cursor()
    cur.execute("SELECT stock_quantity FROM products WHERE product_id=%s", (product,)); cur_stock = cur.fetchone()[0]
    cur.execute("UPDATE products SET stock_quantity=%s WHERE product_id=%s", (n, product))
    cur.execute("INSERT INTO inventory_log(product_id,change_qty,reason,note) VALUES (%s,%s,'correction','test setup')", (product, n - cur_stock))
    c.commit(); c.close()

def state(product):
    c = conn(); cur = c.cursor()
    cur.execute("SELECT stock_quantity FROM products WHERE product_id=%s", (product,)); s = cur.fetchone()[0]
    cur.execute("SELECT coalesce(sum(change_qty),0) FROM inventory_log WHERE product_id=%s", (product,)); l = cur.fetchone()[0]
    c.close(); return s, l

print("=== Test 1: two buyers, last unit, same instant (repeated 200 times) ===")
bad = 0
for i in range(200):
    set_stock(5002, 1)
    b = threading.Barrier(2)
    with ThreadPoolExecutor(2) as ex:
        res = [f.result()[0] for f in [ex.submit(buy, 100001 + i, 5002, 1, b) for _ in range(2)]]
    stock, ledger = state(5002)
    if sorted(res) != ["OK", "OUT_OF_STOCK"] or stock != 0 or ledger != 0: bad += 1; print("FAIL", res, stock, ledger)
print(f"rounds=200  failures={bad}  -> {'PASS' if bad == 0 else 'FAIL'}")

print("\n=== Test 2: flash sale, 400 orders for 1 product with stock 100, 80 parallel connections ===")
set_stock(5003, 100)
b = threading.Barrier(80)
def job(i):
    return buy(100100 + i, 5003, 1, b if i < 80 else None)
# warm the pool so connection set-up is not counted as order latency
with ThreadPoolExecutor(80) as ex:
    list(ex.map(lambda _: (pooled(), time.sleep(0.3)), range(80)))
t0 = time.perf_counter()
with ThreadPoolExecutor(80) as ex:
    res = list(ex.map(job, range(400)))
wall = time.perf_counter() - t0
ok = sum(r[0] == "OK" for r in res); oos = sum(r[0] == "OUT_OF_STOCK" for r in res); other = 400 - ok - oos
lat = sorted(r[1] for r in res)
stock, ledger = state(5003)
print(f"sold={ok} out_of_stock={oos} other_errors={other}  final_stock={stock} ledger_sum={ledger}")
print(f"wall time {wall:.2f}s for 400 orders ({400/wall:.0f}/s)   latency p50={statistics.median(lat)*1000:.0f}ms  p95={lat[int(.95*400)]*1000:.0f}ms  max={lat[-1]*1000:.0f}ms")
print("PASS" if (ok == 100 and oos == 300 and other == 0 and stock == 0 and ledger == 0) else "FAIL")

print("\n=== Test 3: contrast, a naive trigger-style design (check stock, THEN decrement) ===")
c = conn(); cur = c.cursor()
cur.execute("""
CREATE OR REPLACE FUNCTION place_order_naive(c int, p int, q int) RETURNS int LANGUAGE plpgsql AS $$
DECLARE s int;
BEGIN
  SELECT stock_quantity INTO s FROM products WHERE product_id = p;          -- read (no lock)
  IF s < q THEN RAISE EXCEPTION 'OUT_OF_STOCK' USING ERRCODE='KK001'; END IF;
  PERFORM pg_sleep(0.05);                                                    -- widen the window; real traffic gets there by luck
  UPDATE products SET stock_quantity = s - q WHERE product_id = p;           -- write the value we READ
  RETURN 1;
END $$;""")
c.commit(); c.close()
lost = 0
for i in range(20):
    set_stock(5004, 1)
    b = threading.Barrier(2)
    with ThreadPoolExecutor(2) as ex:
        res = [f.result()[0] for f in [ex.submit(buy, 100001, 5004, 1, b, "place_order_naive") for _ in range(2)]]
    if res.count("OK") == 2: lost += 1
print(f"naive design: both buyers got the last unit in {lost} of 20 rounds (each = one oversold order)")
