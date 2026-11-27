#!/bin/bash
# Runs the whole solution top to bottom against a FRESH load of the bundle.
#   ./run_all.sh "postgresql://user:pass@host/db"
# Prerequisite: schema.sql and load.sql from the bundle already run (fresh load), see ../reset.sh
set -e
URL="${1:-$DATABASE_URL}"
cd "$(dirname "$0")"
for f in 01_audit.sql 02_cleanup.sql 03_schema.sql 04_order_placement.sql 05_reports.sql 06_improvement_stock_integrity.sql 07_verify.sql; do
  echo ">>> $f"; psql "$URL" -q -v ON_ERROR_STOP=1 -f "$f" > "/tmp/out_$f.txt" 2>&1 && tail -3 "/tmp/out_$f.txt" | head -2 | cut -c1-120 || { cat "/tmp/out_$f.txt"; exit 1; }
done
echo "ALL FILES RAN"
