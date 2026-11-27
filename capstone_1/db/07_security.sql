-- =====================================================================
-- PHASE 4 : Security & Access Control (RBAC)
--
--   DB login role      used by                  privileges
--   ----------------   ----------------------   ---------------------------------
--   payroll_hr         ADMIN / HR app sessions  full DML + procedures + reports
--   payroll_employee   EMPLOYEE app sessions    read-only, OWN rows only (RLS),
--                                               may only INSERT own PENDING leave
--   payroll_auth       login screen only        EXECUTE fn_authenticate() only
--
-- The app sets  app.emp_id / app.username  on each connection; Row-Level
-- Security policies use app.emp_id to restrict employees to their rows.
-- Requires PostgreSQL 15+ (security_invoker views).
-- =====================================================================

SET client_min_messages = warning;

DO $$
DECLARE r TEXT;
BEGIN
    FOREACH r IN ARRAY ARRAY['payroll_hr','payroll_employee','payroll_auth'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('CREATE ROLE %I LOGIN', r);
        END IF;
    END LOOP;
END $$;
-- Change these in production (and in the app's .env)
ALTER ROLE payroll_hr       PASSWORD 'hr_db_pass';
ALTER ROLE payroll_employee PASSWORD 'emp_db_pass';
ALTER ROLE payroll_auth     PASSWORD 'auth_db_pass';

-- Start from zero privileges -------------------------------------------
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES    IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL PROCEDURES IN SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO payroll_hr, payroll_employee, payroll_auth;

-- Helper: current application employee (NULL if not set) ---------------
CREATE OR REPLACE FUNCTION fn_current_emp() RETURNS INT
LANGUAGE sql STABLE AS $$
    SELECT NULLIF(current_setting('app.emp_id', TRUE), '')::INT;
$$;

-- Authentication (SECURITY DEFINER: callers never see password hashes)
CREATE OR REPLACE FUNCTION fn_authenticate(p_username TEXT, p_password TEXT)
RETURNS TABLE (user_id INT, username VARCHAR, role VARCHAR, emp_id INT, display_name TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    SELECT u.user_id, u.username, u.role, u.emp_id,
           COALESCE(e.first_name || ' ' || e.last_name, u.username)
    FROM app_user u LEFT JOIN employee e ON e.emp_id = u.emp_id
    WHERE u.username = p_username
      AND u.password_hash = crypt(p_password, u.password_hash);
$$;
REVOKE ALL ON FUNCTION fn_authenticate(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_authenticate(TEXT, TEXT) TO payroll_auth;

-- ---------------------------------------------------------------------
-- HR / ADMIN : full access
-- ---------------------------------------------------------------------
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO payroll_hr;
REVOKE UPDATE, DELETE ON audit_log FROM payroll_hr;          -- audit is append-only
REVOKE INSERT         ON audit_log FROM payroll_hr;          -- only the trigger writes it
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO payroll_hr;
GRANT EXECUTE ON ALL FUNCTIONS  IN SCHEMA public TO payroll_hr;
GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA public TO payroll_hr;
REVOKE EXECUTE ON FUNCTION fn_authenticate(TEXT, TEXT) FROM payroll_hr;

-- ---------------------------------------------------------------------
-- EMPLOYEE : read-only on own records
-- ---------------------------------------------------------------------
GRANT SELECT ON department, designation, holiday, leave_type,
                employee, attendance, leave_request, payroll, salary_structure
             TO payroll_employee;
GRANT SELECT ON vw_salary_slip TO payroll_employee;
GRANT INSERT (emp_id, leave_type_id, start_date, end_date, reason)
             ON leave_request TO payroll_employee;          -- apply for leave only
GRANT USAGE ON SEQUENCE leave_request_leave_id_seq TO payroll_employee;
GRANT EXECUTE ON FUNCTION fn_current_emp(), fn_is_working_day(DATE),
                          fn_working_days_between(DATE, DATE),
                          fn_leave_days(INT, DATE, DATE, BOOLEAN),
                          fn_attendance_summary(DATE),
                          fn_salary_slip(INT, DATE)
             TO payroll_employee;

-- Views must apply the caller's RLS, not the owner's
ALTER VIEW vw_salary_slip          SET (security_invoker = on);
ALTER VIEW vw_payroll_cost_by_dept SET (security_invoker = on);

-- ---------------------------------------------------------------------
-- Row-Level Security
-- ---------------------------------------------------------------------
ALTER TABLE employee         ENABLE ROW LEVEL SECURITY;
ALTER TABLE attendance       ENABLE ROW LEVEL SECURITY;
ALTER TABLE leave_request    ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll          ENABLE ROW LEVEL SECURITY;
ALTER TABLE salary_structure ENABLE ROW LEVEL SECURITY;

DO $$
DECLARE t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY['employee','attendance','leave_request','payroll','salary_structure'] LOOP
        EXECUTE format('DROP POLICY IF EXISTS hr_full ON %I', t);
        EXECUTE format('CREATE POLICY hr_full ON %I TO payroll_hr USING (true) WITH CHECK (true)', t);
        EXECUTE format('DROP POLICY IF EXISTS emp_read_own ON %I', t);
        EXECUTE format('CREATE POLICY emp_read_own ON %I FOR SELECT TO payroll_employee
                        USING (emp_id = fn_current_emp())', t);
    END LOOP;
END $$;

-- Employees may file leave only for themselves and only as PENDING
DROP POLICY IF EXISTS emp_apply_leave ON leave_request;
CREATE POLICY emp_apply_leave ON leave_request FOR INSERT TO payroll_employee
    WITH CHECK (emp_id = fn_current_emp() AND status = 'PENDING' AND reviewed_by IS NULL);
