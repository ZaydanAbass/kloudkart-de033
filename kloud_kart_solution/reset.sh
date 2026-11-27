#!/bin/bash
# Rebuild the database from the shipped bundle (fresh load).
export PGPASSWORD=pw
cd "$(dirname "$0")"
psql "postgresql://claude:pw@localhost/postgres" -q -c "DROP DATABASE IF EXISTS kloudkart WITH (FORCE)" -c "CREATE DATABASE kloudkart"
export DATABASE_URL="postgresql://claude:pw@localhost/kloudkart"
psql "$DATABASE_URL" -q -v ON_ERROR_STOP=1 -f schema.sql 2>&1 | grep -v NOTICE
psql "$DATABASE_URL" -q -v ON_ERROR_STOP=1 -f load.sql 2>&1 | tail -9
