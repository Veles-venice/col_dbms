-- Phase 3 report outputs on the Phase 2 sample data (run: psql -d payroll_db -f perf/run_reports.sql)
\pset footer off
\echo '===== R1  Monthly attendance summary - October 2026 ====='
SELECT emp_code, employee_name, department, working_days AS wd, present, half_day, absent,
       paid_leave, unpaid_leave, late_marks, attendance_pct AS "att_%" FROM fn_attendance_summary('2026-10-01');
\echo '===== R2  Salary slip - EMP003 Rohan Iyer, October 2026 ====='
\x on
SELECT * FROM fn_salary_slip(3, '2026-10-01');
\x off
\echo '===== R2b Payroll register - October 2026 ====='
SELECT emp_code, employee_name, working_days AS wd, present_days AS present, paid_leave_days AS pl, lop_days AS lop,
       gross_earnings, pf_deduction, tax_deduction, net_pay FROM vw_salary_slip WHERE pay_month='2026-10-01' ORDER BY emp_code;
\echo '===== R3  Late-marks report - October 2026 ====='
SELECT * FROM fn_late_marks_report('2026-10-01', '2026-10-31');
\echo '===== Department payroll cost, Aug-Oct 2026 ====='
SELECT * FROM vw_payroll_cost_by_dept ORDER BY pay_month, dept_name;
