-- =====================================================================
-- PHASE 3 : Indexes for the report queries
-- (PK / UNIQUE constraints from Phase 1 already index
--  attendance(emp_id, att_date) and payroll(emp_id, pay_month).)
-- Measured impact: see perf/benchmark.sh and docs/explain_before_after.txt
-- =====================================================================

-- R1 / R3 filter attendance by a DATE RANGE across all employees.
-- The existing UNIQUE(emp_id, att_date) index cannot serve a range on
-- its 2nd column, so a date-leading covering index is added.
CREATE INDEX IF NOT EXISTS idx_attendance_date_cover
    ON attendance (att_date) INCLUDE (emp_id, status, check_in);

-- Leave overlap trigger, fn_leave_days() and quota check:
-- only APPROVED/PENDING rows matter -> partial index
CREATE INDEX IF NOT EXISTS idx_leave_emp_active
    ON leave_request (emp_id, start_date, end_date)
    WHERE status IN ('APPROVED','PENDING');

-- Dept-wise payroll cost / monthly payroll listing
CREATE INDEX IF NOT EXISTS idx_payroll_month ON payroll (pay_month);

-- Foreign-key join columns (PostgreSQL does not index FKs automatically)
CREATE INDEX IF NOT EXISTS idx_employee_dept    ON employee (dept_id);
CREATE INDEX IF NOT EXISTS idx_employee_manager ON employee (manager_id);

ANALYZE;
