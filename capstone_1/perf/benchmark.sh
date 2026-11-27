#!/usr/bin/env bash
# =====================================================================
# PHASE 3 : Index impact benchmark (EXPLAIN ANALYZE before vs after)
#
# Builds a throw-away database `payroll_perf` with the EXACT Phase 1
# schema + Phase 2 functions/triggers, loads production-scale data
# (2,000 employees x 1 year of attendance ~ 520k rows), then runs the
# R1 / R3 report queries before and after db/06_indexes.sql.
# Output -> docs/explain_before_after.txt
# =====================================================================
set -euo pipefail
cd "$(dirname "$0")/.."
DB=payroll_perf
OUT=docs/explain_before_after.txt

psql -q -d postgres -c "DROP DATABASE IF EXISTS $DB;" -c "CREATE DATABASE $DB;"
for f in db/01_schema.sql db/02_functions.sql db/03_triggers.sql db/05_reports.sql; do
    psql -q -v ON_ERROR_STOP=1 -d $DB -f "$f"
done

psql -q -v ON_ERROR_STOP=1 -d $DB <<'SQL'
INSERT INTO department (dept_name, location)
SELECT 'Dept ' || g, 'City ' || g FROM generate_series(1, 20) g;
INSERT INTO designation (title, grade) VALUES ('Associate','G1'), ('Lead','G3');
INSERT INTO employee (emp_code, first_name, last_name, email, dept_id, desig_id, date_of_joining, shift_start)
SELECT 'P' || LPAD(g::TEXT, 5, '0'), 'First' || g, 'Last' || g, 'p' || g || '@corp.in',
       1 + g % 20, 1 + g % 2, '2024-01-01', CASE WHEN g % 3 = 0 THEN '10:00'::TIME ELSE '09:30'::TIME END
FROM generate_series(1, 2000) g;

-- Bulk load: triggers are skipped ONLY for this synthetic load
SET session_replication_role = replica;
INSERT INTO attendance (emp_id, att_date, check_in, check_out, status)
SELECT e.emp_id, d::DATE,
       e.shift_start + make_interval(mins => (abs(hashtext(e.emp_id || '-' || d)) % 60) - 20),
       e.shift_start + make_interval(mins => 540),
       CASE WHEN abs(hashtext(d || '-' || e.emp_id)) % 100 < 5 THEN 'HALF_DAY' ELSE 'PRESENT' END
FROM employee e
CROSS JOIN generate_series('2025-11-01'::DATE, '2026-10-31'::DATE, INTERVAL '1 day') d
WHERE EXTRACT(ISODOW FROM d) < 6;
SET session_replication_role = origin;
SQL
psql -q -d $DB -c "VACUUM ANALYZE"   # normal autovacuum state

ROWS=$(psql -At -d $DB -c "SELECT COUNT(*) FROM attendance")

R3="SELECT e.emp_code, COUNT(*) AS late_days,
       ROUND(AVG(EXTRACT(EPOCH FROM (a.check_in - e.shift_start))/60),1) AS avg_late
FROM attendance a JOIN employee e ON e.emp_id = a.emp_id
WHERE a.att_date BETWEEN '2026-10-01' AND '2026-10-31'
  AND a.status <> 'ABSENT'
  AND a.check_in > e.shift_start + INTERVAL '10 minutes'
GROUP BY e.emp_code ORDER BY late_days DESC LIMIT 10"

R1="SELECT a.emp_id,
       COUNT(*) FILTER (WHERE a.status='PRESENT')  AS present,
       COUNT(*) FILTER (WHERE a.status='HALF_DAY') AS half_day
FROM attendance a
WHERE a.att_date BETWEEN '2026-10-01' AND '2026-10-31'
GROUP BY a.emp_id"

run() { psql -d $DB -c "EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) $1"; }
best() { # median-ish: run 5 times, report fastest execution time
    for i in 1 2 3 4 5; do psql -At -d $DB -c "EXPLAIN (ANALYZE, FORMAT JSON) $1" \
      | python3 -c "import json,sys; print(json.load(sys.stdin)[0]['Execution Time'])"; done | sort -n | head -1; }

{
echo "PHASE 3 - INDEX IMPACT BENCHMARK"
echo "Database: $DB   attendance rows: $ROWS   employees: 2000"
echo "PostgreSQL: $(psql -At -d $DB -c 'SHOW server_version')"
echo
echo "############## BEFORE (only PK / UNIQUE indexes from Phase 1) ##############"
echo; echo "--- R3 Late-marks report (October 2026) ---"; run "$R3"
echo; echo "--- R1 Monthly attendance summary core aggregate (October 2026) ---"; run "$R1"
B3=$(best "$R3"); B1=$(best "$R1")

psql -q -d $DB -f db/06_indexes.sql
psql -q -d $DB -c "VACUUM ANALYZE"

echo; echo "############## AFTER db/06_indexes.sql ##############"
echo; echo "--- R3 Late-marks report (October 2026) ---"; run "$R3"
echo; echo "--- R1 Monthly attendance summary core aggregate (October 2026) ---"; run "$R1"
A3=$(best "$R3"); A1=$(best "$R1")

echo; echo "############## SUMMARY (best of 5 runs, ms) ##############"
python3 - "$B3" "$A3" "$B1" "$A1" <<'PY'
import sys
b3,a3,b1,a1 = map(float, sys.argv[1:])
print(f"{'Query':38}{'Before':>10}{'After':>10}{'Speed-up':>10}")
print(f"{'R3 Late-marks report':38}{b3:>10.2f}{a3:>10.2f}{b3/a3:>9.1f}x")
print(f"{'R1 Attendance summary aggregate':38}{b1:>10.2f}{a1:>10.2f}{b1/a1:>9.1f}x")
PY
} | tee "$OUT"
