-- =====================================================================
-- PHASE 2 : Stored functions & procedures
-- Salary calculation, tax deduction, payroll generation, salary revision
-- =====================================================================

-- Working day = Mon-Fri and not a declared holiday ---------------------
CREATE OR REPLACE FUNCTION fn_is_working_day(p_date DATE)
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
    SELECT EXTRACT(ISODOW FROM p_date) < 6
       AND NOT EXISTS (SELECT 1 FROM holiday h WHERE h.holiday_date = p_date);
$$;

CREATE OR REPLACE FUNCTION fn_working_days_between(p_from DATE, p_to DATE)
RETURNS INT LANGUAGE sql STABLE AS $$
    SELECT COUNT(*)::INT
    FROM generate_series(p_from, p_to, INTERVAL '1 day') AS d
    WHERE fn_is_working_day(d::DATE);
$$;

-- Salary structure in force for an employee on a given date ------------
CREATE OR REPLACE FUNCTION fn_salary_on(p_emp INT, p_date DATE)
RETURNS salary_structure LANGUAGE sql STABLE AS $$
    SELECT s.* FROM salary_structure s
    WHERE s.emp_id = p_emp
      AND s.effective_from <= p_date
      AND (s.effective_to IS NULL OR s.effective_to >= p_date)
    ORDER BY s.effective_from DESC
    LIMIT 1;
$$;

-- Financial year label (Apr-Mar) for a date, e.g. 2026-11-01 -> '2026-27'
CREATE OR REPLACE FUNCTION fn_financial_year(p_date DATE)
RETURNS VARCHAR LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN EXTRACT(MONTH FROM p_date) >= 4
                THEN EXTRACT(YEAR FROM p_date)::INT || '-' || LPAD(((EXTRACT(YEAR FROM p_date)::INT + 1) % 100)::TEXT, 2, '0')
                ELSE (EXTRACT(YEAR FROM p_date)::INT - 1) || '-' || LPAD((EXTRACT(YEAR FROM p_date)::INT % 100)::TEXT, 2, '0')
           END;
$$;

-- Annual income tax using slab table of the regime --------------------
-- taxable = annual_gross - std_deduction   (new regime: no 80C/PF deduction)
-- slab tax -> rebate (zero tax if taxable <= rebate_limit) -> + cess
CREATE OR REPLACE FUNCTION fn_annual_tax(p_annual_gross NUMERIC,
                                         p_fy           VARCHAR)
RETURNS NUMERIC LANGUAGE plpgsql STABLE AS $$
DECLARE
    r        tax_regime%ROWTYPE;
    v_taxable NUMERIC;
    v_tax     NUMERIC := 0;
    s         RECORD;
BEGIN
    SELECT * INTO r FROM tax_regime WHERE financial_year = p_fy;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No tax regime configured for FY %', p_fy;
    END IF;

    v_taxable := GREATEST(p_annual_gross - r.std_deduction, 0);
    IF v_taxable <= r.rebate_limit THEN
        RETURN 0;
    END IF;

    FOR s IN SELECT * FROM tax_slab WHERE regime_id = r.regime_id ORDER BY lower_limit LOOP
        EXIT WHEN v_taxable <= s.lower_limit;
        v_tax := v_tax + (LEAST(v_taxable, COALESCE(s.upper_limit, v_taxable)) - s.lower_limit)
                         * s.rate_percent / 100;
    END LOOP;

    RETURN ROUND(v_tax * (1 + r.cess_percent / 100), 2);
END;
$$;

-- Paid / unpaid approved-leave working days of an employee in a range ---
CREATE OR REPLACE FUNCTION fn_leave_days(p_emp INT, p_from DATE, p_to DATE, p_paid BOOLEAN)
RETURNS NUMERIC LANGUAGE sql STABLE AS $$
    SELECT COALESCE(SUM(fn_working_days_between(GREATEST(l.start_date, p_from),
                                                LEAST(l.end_date, p_to))), 0)
    FROM leave_request l
    JOIN leave_type t ON t.leave_type_id = l.leave_type_id
    WHERE l.emp_id = p_emp
      AND l.status = 'APPROVED'
      AND t.is_paid = p_paid
      AND l.start_date <= p_to AND l.end_date >= p_from;
$$;

-- ---------------------------------------------------------------------
-- Core salary calculation for one employee & month (no side-effects)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_calculate_salary(p_emp INT, p_month DATE)
RETURNS TABLE (
    emp_id INT, salary_id INT, pay_month DATE,
    working_days NUMERIC, present_days NUMERIC, paid_leave_days NUMERIC, lop_days NUMERIC,
    gross_earnings NUMERIC, pf_deduction NUMERIC, tax_deduction NUMERIC, net_pay NUMERIC
) LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_start     DATE := date_trunc('month', p_month)::DATE;
    v_end       DATE := (date_trunc('month', p_month) + INTERVAL '1 month - 1 day')::DATE;
    v_doj       DATE;
    v_sal       salary_structure;
    v_month_wd  NUMERIC;    -- working days in the whole month
    v_elig_wd   NUMERIC;    -- working days on/after joining
    v_present   NUMERIC;
    v_paidleave NUMERIC;
    v_payable   NUMERIC;
    v_full_gross NUMERIC;
    v_gross     NUMERIC;
    v_pf        NUMERIC;
    v_tax       NUMERIC;
BEGIN
    SELECT e.date_of_joining INTO v_doj FROM employee e WHERE e.emp_id = p_emp;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Employee % does not exist', p_emp;
    END IF;
    IF v_doj > v_end THEN
        RAISE EXCEPTION 'Employee % joined on %, after pay month %', p_emp, v_doj, v_start;
    END IF;

    v_sal := fn_salary_on(p_emp, v_end);
    IF v_sal.salary_id IS NULL THEN
        RAISE EXCEPTION 'No salary structure for employee % in %', p_emp, to_char(v_start, 'Mon YYYY');
    END IF;

    v_month_wd := fn_working_days_between(v_start, v_end);
    v_elig_wd  := fn_working_days_between(GREATEST(v_start, v_doj), v_end);

    SELECT COALESCE(SUM(CASE a.status WHEN 'PRESENT' THEN 1 WHEN 'HALF_DAY' THEN 0.5 ELSE 0 END), 0)
      INTO v_present
      FROM attendance a
     WHERE a.emp_id = p_emp AND a.att_date BETWEEN v_start AND v_end
       AND fn_is_working_day(a.att_date);

    v_paidleave := fn_leave_days(p_emp, GREATEST(v_start, v_doj), v_end, TRUE);
    v_payable   := LEAST(v_elig_wd, v_present + v_paidleave);

    v_full_gross := v_sal.basic + v_sal.hra + v_sal.allowances;
    v_gross := ROUND(v_full_gross * v_payable / NULLIF(v_month_wd, 0), 2);
    v_pf    := ROUND(v_sal.basic * v_payable / NULLIF(v_month_wd, 0) * v_sal.pf_percent / 100, 2);

    -- monthly TDS = annual tax on the full (annualised) structure / 12
    v_tax := ROUND(fn_annual_tax(v_full_gross * 12, fn_financial_year(v_start)) / 12, 2);
    v_tax := LEAST(v_tax, GREATEST(v_gross - v_pf, 0));   -- never negative net

    RETURN QUERY SELECT p_emp, v_sal.salary_id, v_start,
        v_elig_wd, v_present, v_paidleave, v_elig_wd - v_payable,
        COALESCE(v_gross, 0), COALESCE(v_pf, 0), v_tax,
        COALESCE(v_gross, 0) - COALESCE(v_pf, 0) - v_tax;
END;
$$;

-- ---------------------------------------------------------------------
-- Generate (or regenerate) payroll for one employee. Upsert.
-- Called inside a caller-managed transaction (see Phase 4).
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_generate_payroll(p_emp INT, p_month DATE)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO payroll (emp_id, salary_id, pay_month, working_days, present_days,
                         paid_leave_days, lop_days, gross_earnings, pf_deduction,
                         tax_deduction, net_pay)
    SELECT c.emp_id, c.salary_id, c.pay_month, c.working_days, c.present_days,
           c.paid_leave_days, c.lop_days, c.gross_earnings, c.pf_deduction,
           c.tax_deduction, c.net_pay
    FROM fn_calculate_salary(p_emp, p_month) c
    ON CONFLICT (emp_id, pay_month) DO UPDATE SET
        salary_id       = EXCLUDED.salary_id,
        working_days    = EXCLUDED.working_days,
        present_days    = EXCLUDED.present_days,
        paid_leave_days = EXCLUDED.paid_leave_days,
        lop_days        = EXCLUDED.lop_days,
        gross_earnings  = EXCLUDED.gross_earnings,
        pf_deduction    = EXCLUDED.pf_deduction,
        tax_deduction   = EXCLUDED.tax_deduction,
        net_pay         = EXCLUDED.net_pay,
        generated_at    = now();
END;
$$;

-- Run payroll for every active employee who had joined by month end.
-- All-or-nothing: any failure raises and the caller's transaction rolls back.
CREATE OR REPLACE PROCEDURE sp_run_monthly_payroll(p_month DATE, INOUT p_count INT DEFAULT 0)
LANGUAGE plpgsql AS $$
DECLARE
    e RECORD;
    v_end DATE := (date_trunc('month', p_month) + INTERVAL '1 month - 1 day')::DATE;
BEGIN
    p_count := 0;
    FOR e IN SELECT emp_id FROM employee
             WHERE status = 'ACTIVE' AND date_of_joining <= v_end
             ORDER BY emp_id
    LOOP
        CALL sp_generate_payroll(e.emp_id, p_month);
        p_count := p_count + 1;
    END LOOP;
END;
$$;

-- ---------------------------------------------------------------------
-- Salary revision: close current structure and open a new one.
-- Locks the current row (FOR UPDATE) so concurrent revisions serialise.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_revise_salary(p_emp INT, p_basic NUMERIC, p_hra NUMERIC,
                                             p_allow NUMERIC, p_effective DATE)
LANGUAGE plpgsql AS $$
DECLARE
    v_cur salary_structure;
BEGIN
    SELECT * INTO v_cur FROM salary_structure
     WHERE emp_id = p_emp AND effective_to IS NULL
     FOR UPDATE;

    IF FOUND THEN
        IF p_effective <= v_cur.effective_from THEN
            RAISE EXCEPTION 'Revision date % must be after current structure start %',
                            p_effective, v_cur.effective_from;
        END IF;
        UPDATE salary_structure SET effective_to = p_effective - 1
         WHERE salary_id = v_cur.salary_id;
    END IF;

    INSERT INTO salary_structure (emp_id, basic, hra, allowances, pf_percent, effective_from)
    VALUES (p_emp, p_basic, p_hra, p_allow, COALESCE(v_cur.pf_percent, 12), p_effective);
END;
$$;
