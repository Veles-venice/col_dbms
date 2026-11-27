#!/usr/bin/env bash
# Builds the whole database from scratch: Phase 1 -> Phase 4 scripts in order.
# Usage:  PGHOST=localhost PGUSER=postgres ./setup_db.sh [dbname]
set -euo pipefail
DB="${1:-payroll_db}"
cd "$(dirname "$0")"

psql -v ON_ERROR_STOP=1 -q -d postgres -c "DROP DATABASE IF EXISTS $DB;" -c "CREATE DATABASE $DB;"

for f in db/01_schema.sql db/02_functions.sql db/03_triggers.sql db/04_seed.sql \
         db/05_reports.sql db/06_indexes.sql db/07_security.sql; do
    echo ">> $f"
    psql -v ON_ERROR_STOP=1 -q -d "$DB" -f "$f"
done
echo "Database '$DB' ready."
