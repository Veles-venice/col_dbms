-- =====================================================================
-- PHASE 3 : Query & Report development (uses Phase 2 data)
--   R1  Monthly attendance summary
--   R2  Salary slip per employee
--   R3  Late-marks report
-- Grace period for late arrival: 10 minutes after shift_start.
-- =====================================================================

-- R1 ------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_attendance_summary(p_month DATE)
RETURNS TABLE (
    emp_id INT, emp_code VARCHAR, employee_name TEXT, department VARCHAR,
    working_days INT, present BIGINT, half_day BIGINT, absent BIGINT,
    paid_leave NUMERIC, unpaid_leave NUMERIC, late_marks BIGINT,
    unmarked INT, attendance_pct NUMERIC
) LANGUAGE sql STABLE AS $$
    WITH bounds AS (
        SELECT date_trunc('month', p_month)::DATE AS m_start,
               (date_trunc('month', p_month) + INTERVAL '1 month - 1 day')::DATE AS m_end
    ), agg AS (
        SELECT a.emp_id,
               COUNT(*) FILTER (WHERE a.status = 'PRESENT')  AS present,
               COUNT(*) FILTER (WHERE a.status = 'HALF_DAY') AS half_day,
               COUNT(*) FILTER (WHERE a.status = 'ABSENT')   AS absent,
               COUNT(*) FILTER (WHERE a.status <> 'ABSENT'
                                  AND a.check_in > e.shift_start + INTERVAL '10 minutes') AS late_marks,
               COUNT(*) AS marked
        FROM attendance a
        JOIN employee e ON e.emp_id = a.emp_id
        CROSS JOIN bounds b
        WHERE a.att_date BETWEEN b.m_start AND b.m_end
        GROUP BY a.emp_id
    )
    SELECT e.emp_id, e.emp_code, e.first_name || ' ' || e.last_name, d.dept_name,
           wd.n,
           COALESCE(g.present, 0), COALESCE(g.half_day, 0), COALESCE(g.absent, 0),
           fn_leave_days(e.emp_id, GREATEST(b.m_start, e.date_of_joining), b.m_end, TRUE),
           fn_leave_days(e.emp_id, GREATEST(b.m_start, e.date_of_joining), b.m_end, FALSE),
           COALESCE(g.late_marks, 0),
           GREATEST(wd.n - COALESCE(g.marked, 0)::INT
                    - fn_leave_days(e.emp_id, GREATEST(b.m_start, e.date_of_joining), b.m_end, TRUE)::INT
                    - fn_leave_days(e.emp_id, GREATEST(b.m_start, e.date_of_joining), b.m_end, FALSE)::INT, 0),
           ROUND(100.0 * (COALESCE(g.present, 0) + 0.5 * COALESCE(g.half_day, 0)) / NULLIF(wd.n, 0), 1)
    FROM employee e
    JOIN department d ON d.dept_id = e.dept_id
    CROSS JOIN bounds b
    CROSS JOIN LATERAL (SELECT fn_working_days_between(GREATEST(b.m_start, e.date_of_joining), b.m_end) AS n) wd
    LEFT JOIN agg g ON g.emp_id = e.emp_id
    WHERE e.date_of_joining <= b.m_end
    ORDER BY e.emp_code;
$$;

-- R2 ------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_salary_slip AS
SELECT p.payroll_id, p.emp_id, e.emp_code,
       e.first_name || ' ' || e.last_name AS employee_name,
       d.dept_name AS department, g.title AS designation,
       to_char(p.pay_month, 'Mon YYYY') AS pay_period, p.pay_month,
       s.basic AS basic_full, s.hra AS hra_full, s.allowances AS allowances_full,
       p.working_days, p.present_days, p.paid_leave_days, p.lop_days,
       ROUND(s.basic * r.ratio, 2)                                    AS basic_earned,
       ROUND(s.hra   * r.ratio, 2)                                    AS hra_earned,
       p.gross_earnings - ROUND(s.basic * r.ratio, 2) - ROUND(s.hra * r.ratio, 2) AS allowances_earned,
       p.gross_earnings, p.pf_deduction, p.tax_deduction,
       p.pf_deduction + p.tax_deduction AS total_deductions,
       p.net_pay, p.generated_at
FROM payroll p
JOIN employee e         ON e.emp_id = p.emp_id
JOIN department d       ON d.dept_id = e.dept_id
JOIN designation g      ON g.desig_id = e.desig_id
JOIN salary_structure s ON s.salary_id = p.salary_id
-- payable days / working days of the full month (same ratio fn_calculate_salary uses)
CROSS JOIN LATERAL (
    SELECT (p.working_days - p.lop_days)
           / NULLIF(fn_working_days_between(p.pay_month, (p.pay_month + INTERVAL '1 month - 1 day')::DATE), 0) AS ratio
) r;

CREATE OR REPLACE FUNCTION fn_salary_slip(p_emp INT, p_month DATE)
RETURNS SETOF vw_salary_slip LANGUAGE sql STABLE AS $$
    SELECT * FROM vw_salary_slip
    WHERE emp_id = p_emp AND pay_month = date_trunc('month', p_month)::DATE;
$$;

-- R3 ------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_late_marks_report(p_from DATE, p_to DATE)
RETURNS TABLE (
    emp_code VARCHAR, employee_name TEXT, department VARCHAR, shift_start TIME,
    late_days BIGINT, avg_minutes_late NUMERIC, max_minutes_late NUMERIC,
    late_dates TEXT
) LANGUAGE sql STABLE AS $$
    SELECT e.emp_code, e.first_name || ' ' || e.last_name, d.dept_name, e.shift_start,
           COUNT(*),
           ROUND(AVG(EXTRACT(EPOCH FROM (a.check_in - e.shift_start)) / 60), 1),
           ROUND(MAX(EXTRACT(EPOCH FROM (a.check_in - e.shift_start)) / 60), 0),
           string_agg(to_char(a.att_date, 'DD-Mon'), ', ' ORDER BY a.att_date)
    FROM attendance a
    JOIN employee e   ON e.emp_id = a.emp_id
    JOIN department d ON d.dept_id = e.dept_id
    WHERE a.att_date BETWEEN p_from AND p_to
      AND a.status <> 'ABSENT'
      AND a.check_in > e.shift_start + INTERVAL '10 minutes'
    GROUP BY e.emp_code, e.first_name, e.last_name, d.dept_name, e.shift_start
    ORDER BY COUNT(*) DESC, e.emp_code;
$$;

-- Department-wise payroll cost (bonus report used by the dashboard)
CREATE OR REPLACE VIEW vw_payroll_cost_by_dept AS
SELECT p.pay_month, d.dept_name, COUNT(*) AS headcount,
       SUM(p.gross_earnings) AS total_gross, SUM(p.pf_deduction) AS total_pf,
       SUM(p.tax_deduction) AS total_tax, SUM(p.net_pay) AS total_net
FROM payroll p
JOIN employee e   ON e.emp_id = p.emp_id
JOIN department d ON d.dept_id = e.dept_id
GROUP BY p.pay_month, d.dept_name;
