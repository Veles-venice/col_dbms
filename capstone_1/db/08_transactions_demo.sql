-- =====================================================================
-- PHASE 4 : Transaction safety demo (COMMIT / ROLLBACK / SAVEPOINT)
-- Run:  psql -d payroll_db -f db/08_transactions_demo.sql
-- Every scenario leaves the database exactly as it found it, except
-- scenario 1 which COMMITs and is then reverted at the end.
-- =====================================================================
\set ON_ERROR_STOP off
\pset footer off
\echo '================ BEFORE ================'
SELECT salary_id, emp_id, basic, hra, allowances, effective_from, effective_to
FROM salary_structure WHERE emp_id = 4 ORDER BY effective_from;

\echo ''
\echo '== Scenario 1: valid salary revision -> COMMIT =='
BEGIN;
CALL sp_revise_salary(4, 50000, 20000, 13000, '2026-11-01');
COMMIT;
SELECT salary_id, emp_id, basic, effective_from, effective_to
FROM salary_structure WHERE emp_id = 4 ORDER BY effective_from;

\echo ''
\echo '== Scenario 2: revision with NEGATIVE basic -> error -> ROLLBACK =='
\echo '   (old structure must NOT be closed, because both steps are one unit)'
BEGIN;
CALL sp_revise_salary(4, -100, 0, 0, '2026-12-01');
ROLLBACK;
SELECT salary_id, emp_id, basic, effective_from, effective_to
FROM salary_structure WHERE emp_id = 4 ORDER BY effective_from;

\echo ''
\echo '== Scenario 3: monthly payroll run fails half-way -> whole run ROLLBACK =='
\echo '   EMP011 has no salary structure for Nov 2026 -> run aborts, 0 rows kept'
BEGIN;
UPDATE salary_structure SET effective_to = '2026-10-31' WHERE emp_id = 11 AND effective_to IS NULL;
CALL sp_run_monthly_payroll('2026-11-01');
ROLLBACK;
SELECT COUNT(*) AS nov_payroll_rows FROM payroll WHERE pay_month = '2026-11-01';
SELECT emp_id, effective_to FROM salary_structure WHERE emp_id = 11;

\echo ''
\echo '== Scenario 4: SAVEPOINT - keep good work, undo only the failed step =='
BEGIN;
CALL sp_generate_payroll(3, '2026-11-01');
SAVEPOINT before_bad;
INSERT INTO payroll (emp_id, salary_id, pay_month, working_days, present_days, paid_leave_days,
                     lop_days, gross_earnings, pf_deduction, tax_deduction, net_pay)
VALUES (4, 4, '2026-11-01', 20, 20, 0, 0, 1000, 0, 0, -500);      -- negative net -> CHECK fails
ROLLBACK TO SAVEPOINT before_bad;
SELECT emp_id, pay_month, net_pay FROM payroll WHERE pay_month = '2026-11-01';
ROLLBACK;   -- discard the demo entirely
SELECT COUNT(*) AS nov_payroll_rows_after FROM payroll WHERE pay_month = '2026-11-01';

\echo ''
\echo '== Cleanup: undo scenario 1 so the demo is repeatable =='
BEGIN;
DELETE FROM salary_structure WHERE emp_id = 4 AND effective_from = '2026-11-01';
UPDATE salary_structure SET effective_to = NULL WHERE emp_id = 4 AND effective_from = '2026-04-01';
COMMIT;
SELECT salary_id, emp_id, basic, effective_from, effective_to
FROM salary_structure WHERE emp_id = 4 ORDER BY effective_from;
