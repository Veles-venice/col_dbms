-- =====================================================================
-- PHASE 2 : Validation & audit triggers
-- =====================================================================

-- ---------------------------------------------------------------------
-- Attendance validation
--   * no future dates, no dates before joining, employee must be ACTIVE
--   * duplicate entry for the same day is rejected with a clear message
--   * cannot mark PRESENT/HALF_DAY on a day covered by approved leave
--   * cannot change attendance of a month whose payroll is processed
--   * check-in/out required & ordered for PRESENT / HALF_DAY
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_fn_validate_attendance()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_emp employee%ROWTYPE;
BEGIN
    SELECT * INTO v_emp FROM employee WHERE emp_id = NEW.emp_id;

    IF v_emp.status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'ATT_INACTIVE: employee % is not active', v_emp.emp_code;
    END IF;
    IF NEW.att_date > CURRENT_DATE THEN
        RAISE EXCEPTION 'ATT_FUTURE: attendance date % is in the future', NEW.att_date;
    END IF;
    IF NEW.att_date < v_emp.date_of_joining THEN
        RAISE EXCEPTION 'ATT_BEFORE_DOJ: % is before joining date %', NEW.att_date, v_emp.date_of_joining;
    END IF;

    IF EXISTS (SELECT 1 FROM attendance a
               WHERE a.emp_id = NEW.emp_id AND a.att_date = NEW.att_date
                 AND a.att_id <> COALESCE(NEW.att_id, -1)) THEN
        RAISE EXCEPTION 'ATT_DUPLICATE: attendance for % on % already recorded', v_emp.emp_code, NEW.att_date;
    END IF;

    IF NEW.status IN ('PRESENT','HALF_DAY') THEN
        IF NEW.check_in IS NULL OR NEW.check_out IS NULL THEN
            RAISE EXCEPTION 'ATT_TIME_MISSING: check-in and check-out are required for %', NEW.status;
        END IF;
        IF NEW.check_out <= NEW.check_in THEN
            RAISE EXCEPTION 'ATT_TIME_ORDER: check-out % must be after check-in %', NEW.check_out, NEW.check_in;
        END IF;
        IF EXISTS (SELECT 1 FROM leave_request l
                   WHERE l.emp_id = NEW.emp_id AND l.status = 'APPROVED'
                     AND NEW.att_date BETWEEN l.start_date AND l.end_date) THEN
            RAISE EXCEPTION 'ATT_ON_LEAVE: % has approved leave on %', v_emp.emp_code, NEW.att_date;
        END IF;
    ELSIF NEW.status = 'ABSENT' THEN   -- times are meaningless
        NEW.check_in := NULL;
        NEW.check_out := NULL;
    END IF;

    IF EXISTS (SELECT 1 FROM payroll p
               WHERE p.emp_id = NEW.emp_id
                 AND p.pay_month = date_trunc('month', NEW.att_date)::DATE) THEN
        RAISE EXCEPTION 'ATT_LOCKED: payroll for % already processed for %',
                        v_emp.emp_code, to_char(NEW.att_date, 'Mon YYYY');
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_validate_attendance
BEFORE INSERT OR UPDATE ON attendance
FOR EACH ROW EXECUTE FUNCTION trg_fn_validate_attendance();

-- ---------------------------------------------------------------------
-- Leave validation
--   * reject a PENDING/APPROVED request overlapping another
--     PENDING/APPROVED request of the same employee
--   * on approval, enforce yearly quota of paid leave types
--   * on approval, reject if employee already marked present those days
--   * leave cannot start before joining date
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_fn_validate_leave()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_conflict leave_request%ROWTYPE;
    v_type     leave_type%ROWTYPE;
    v_used     NUMERIC;
    v_req      NUMERIC;
    v_doj      DATE;
BEGIN
    IF NEW.end_date < NEW.start_date THEN
        RAISE EXCEPTION 'LEAVE_DATES: end date % is before start date %', NEW.end_date, NEW.start_date;
    END IF;
    IF NEW.status NOT IN ('PENDING','APPROVED') THEN
        RETURN NEW;               -- rejecting / cancelling is always allowed
    END IF;

    SELECT date_of_joining INTO v_doj FROM employee WHERE emp_id = NEW.emp_id;
    IF NEW.start_date < v_doj THEN
        RAISE EXCEPTION 'LEAVE_BEFORE_DOJ: leave starts % before joining date %', NEW.start_date, v_doj;
    END IF;

    SELECT * INTO v_conflict FROM leave_request l
     WHERE l.emp_id = NEW.emp_id
       AND l.leave_id <> COALESCE(NEW.leave_id, -1)
       AND l.status IN ('PENDING','APPROVED')
       AND daterange(l.start_date, l.end_date, '[]') && daterange(NEW.start_date, NEW.end_date, '[]')
     LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'LEAVE_OVERLAP: % to % overlaps % leave #% (% to %)',
              NEW.start_date, NEW.end_date, v_conflict.status, v_conflict.leave_id,
              v_conflict.start_date, v_conflict.end_date;
    END IF;

    IF NEW.status = 'APPROVED' AND (TG_OP = 'INSERT' OR OLD.status <> 'APPROVED') THEN
        SELECT * INTO v_type FROM leave_type WHERE leave_type_id = NEW.leave_type_id;
        v_req := fn_working_days_between(NEW.start_date, NEW.end_date);

        IF v_req = 0 THEN
            RAISE EXCEPTION 'LEAVE_NO_WORKDAY: % to % contains no working day', NEW.start_date, NEW.end_date;
        END IF;

        IF v_type.annual_quota IS NOT NULL THEN
            SELECT COALESCE(SUM(fn_working_days_between(l.start_date, l.end_date)), 0)
              INTO v_used
              FROM leave_request l
             WHERE l.emp_id = NEW.emp_id AND l.leave_type_id = NEW.leave_type_id
               AND l.status = 'APPROVED' AND l.leave_id <> COALESCE(NEW.leave_id, -1)
               AND EXTRACT(YEAR FROM l.start_date) = EXTRACT(YEAR FROM NEW.start_date);
            IF v_used + v_req > v_type.annual_quota THEN
                RAISE EXCEPTION 'LEAVE_QUOTA: % quota % days, used %, requested %',
                      v_type.code, v_type.annual_quota, v_used, v_req;
            END IF;
        END IF;

        IF EXISTS (SELECT 1 FROM attendance a
                   WHERE a.emp_id = NEW.emp_id
                     AND a.att_date BETWEEN NEW.start_date AND NEW.end_date
                     AND a.status IN ('PRESENT','HALF_DAY')) THEN
            RAISE EXCEPTION 'LEAVE_ATT_CONFLICT: employee already marked present within % to %',
                  NEW.start_date, NEW.end_date;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_validate_leave
BEFORE INSERT OR UPDATE ON leave_request
FOR EACH ROW EXECUTE FUNCTION trg_fn_validate_leave();

-- ---------------------------------------------------------------------
-- Salary structure: only one open (effective_to IS NULL) row, no
-- overlapping effective periods for the same employee
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_fn_validate_salary()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM salary_structure s
               WHERE s.emp_id = NEW.emp_id
                 AND s.salary_id <> COALESCE(NEW.salary_id, -1)
                 AND daterange(s.effective_from, s.effective_to, '[]')
                     && daterange(NEW.effective_from, NEW.effective_to, '[]')) THEN
        RAISE EXCEPTION 'SAL_OVERLAP: salary period for employee % overlaps an existing structure', NEW.emp_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_validate_salary
BEFORE INSERT OR UPDATE ON salary_structure
FOR EACH ROW EXECUTE FUNCTION trg_fn_validate_salary();

-- ---------------------------------------------------------------------
-- Generic audit trigger (salary_structure, payroll, leave_request)
-- app.username is set by the application on every connection.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_fn_audit()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    v_id  INT;
    v_row JSONB := to_jsonb(COALESCE(NEW, OLD));
BEGIN
    v_id := (v_row ->> TG_ARGV[0])::INT;     -- PK column name passed as argument
    INSERT INTO audit_log (table_name, action, record_id, db_user, app_user, old_data, new_data)
    VALUES (TG_TABLE_NAME, TG_OP, v_id, session_user,
            NULLIF(current_setting('app.username', TRUE), ''),
            CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END,
            CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END);
    RETURN COALESCE(NEW, OLD);
END;
$$;

CREATE TRIGGER trg_audit_salary  AFTER INSERT OR UPDATE OR DELETE ON salary_structure
FOR EACH ROW EXECUTE FUNCTION trg_fn_audit('salary_id');
CREATE TRIGGER trg_audit_payroll AFTER INSERT OR UPDATE OR DELETE ON payroll
FOR EACH ROW EXECUTE FUNCTION trg_fn_audit('payroll_id');
CREATE TRIGGER trg_audit_leave   AFTER UPDATE OF status ON leave_request
FOR EACH ROW EXECUTE FUNCTION trg_fn_audit('leave_id');
