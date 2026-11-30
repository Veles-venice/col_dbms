-- =====================================================================
-- PROJECT 3 : Smart Office Seat & Co-working Space Allocation System
-- File 08    : Security – RBAC, row-level security, SQL injection      (CO3)
-- "permission denied" lines are EXPECTED negative tests.
-- =====================================================================
\pset pager off

DO $$
DECLARE r TEXT;
BEGIN
  FOREACH r IN ARRAY ARRAY['p3_employee','p3_facility_mgr','p3_security','p3_admin','p3_management'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN EXECUTE format('CREATE ROLE %I NOLOGIN', r); END IF;
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'p3_emp_demo') THEN CREATE ROLE p3_emp_demo LOGIN PASSWORD 'Emp#Demo2026'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'p3_fm_demo')  THEN CREATE ROLE p3_fm_demo  LOGIN PASSWORD 'Fm#Demo2026';  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'p3_sec_demo') THEN CREATE ROLE p3_sec_demo LOGIN PASSWORD 'Sec#Demo2026'; END IF;
END $$;
GRANT p3_employee TO p3_emp_demo;  GRANT p3_facility_mgr TO p3_fm_demo;  GRANT p3_security TO p3_sec_demo;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL PROCEDURES IN SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO p3_employee, p3_facility_mgr, p3_security, p3_admin, p3_management;

-- Employee: discover space, book/cancel/check in through procedures, see OWN bookings only (RLS)
GRANT SELECT ON office, floor, zone, workspace, desk, room, amenity, workspace_amenity,
                v_current_availability, v_room_finder, v_today_schedule TO p3_employee;
GRANT SELECT ON booking TO p3_employee;
GRANT EXECUTE ON FUNCTION fn_workspace_available(INT, TIMESTAMP, TIMESTAMP), fn_free_desks(TEXT, TIMESTAMP, TIMESTAMP) TO p3_employee;
GRANT EXECUTE ON PROCEDURE sp_book_workspace, sp_auto_allocate_desk, sp_cancel_booking, sp_check_in, sp_check_out TO p3_employee;

-- Facility manager: manage the space inventory, see every booking, run the no-show job
GRANT p3_employee TO p3_facility_mgr;
GRANT INSERT, UPDATE ON office, floor, zone, workspace, desk, room, amenity, workspace_amenity TO p3_facility_mgr;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO p3_facility_mgr;
GRANT SELECT ON cancellation, v_no_shows, v_zone_utilization_30d, booking_audit TO p3_facility_mgr;
GRANT INSERT ON cancellation, booking_audit TO p3_facility_mgr;
GRANT UPDATE ON booking TO p3_facility_mgr;        -- written by triggers fired by FM actions
GRANT EXECUTE ON PROCEDURE sp_release_no_shows TO p3_facility_mgr;

-- Security staff: badge events and who is in the building – but not meeting titles
GRANT SELECT, INSERT ON access_log TO p3_security;
GRANT USAGE ON SEQUENCE access_log_log_id_seq TO p3_security;
GRANT SELECT (employee_id, emp_code, full_name, badge_no, is_active) ON employee TO p3_security;
GRANT SELECT (workspace_id, employee_id, period, status) ON booking TO p3_security;           -- column-level, no title

-- Management: aggregated analytics only
GRANT SELECT ON v_zone_utilization_30d, v_current_availability TO p3_management;
GRANT EXECUTE ON FUNCTION fn_utilization_pct(INT, DATE, DATE) TO p3_management;

GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO p3_admin;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO p3_admin;
REVOKE UPDATE, DELETE ON booking_audit, access_log FROM p3_admin;

-- Row-level security: an employee sees only his/her own bookings
ALTER TABLE booking ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS pol_own_bookings ON booking;
DROP POLICY IF EXISTS pol_staff_bookings ON booking;
CREATE POLICY pol_own_bookings ON booking FOR SELECT TO p3_employee
  USING (employee_id = (SELECT employee_id FROM employee WHERE emp_code = current_setting('app.emp_code', true)));
CREATE POLICY pol_staff_bookings ON booking FOR ALL TO p3_facility_mgr, p3_security, p3_admin USING (true) WITH CHECK (true);
GRANT SELECT (employee_id, emp_code) ON employee TO p3_employee;     -- needed by the policy sub-query

\echo '--- RBAC 1: employee inserts a booking directly (bypassing validation) -> permission denied'
SET ROLE p3_emp_demo;
INSERT INTO booking(employee_id, workspace_id, period) VALUES (1, 1, tsrange(localtimestamp, localtimestamp + interval '1 h'));
RESET ROLE;

\echo '--- RBAC 2: RLS – employee E1001 sees only own bookings'
SET ROLE p3_emp_demo;
SET app.emp_code = 'E1001';
SELECT count(*) AS my_rows, count(DISTINCT employee_id) AS distinct_owners FROM booking;
RESET app.emp_code;
RESET ROLE;

\echo '--- RBAC 3: security can see periods but NOT meeting titles (column privilege)'
SET ROLE p3_sec_demo;
SELECT workspace_id, period, status FROM booking LIMIT 2;
SELECT title FROM booking LIMIT 1;                                          -- permission denied
RESET ROLE;

\echo '--- RBAC 4: facility manager can retire a desk; employee cannot'
SET ROLE p3_emp_demo;
UPDATE workspace SET status = 'RETIRED' WHERE ws_code = 'DESK-101';          -- permission denied
RESET ROLE;
SET ROLE p3_fm_demo;
BEGIN; UPDATE workspace SET status = 'MAINTENANCE' WHERE ws_code = 'DESK-101'; ROLLBACK;
RESET ROLE;

\echo '--- Privilege matrix'
SELECT grantee, table_name, string_agg(DISTINCT privilege_type, ',') AS privileges
FROM information_schema.role_table_grants WHERE grantee LIKE 'p3_%' GROUP BY grantee, table_name ORDER BY grantee, table_name;

-- ---------------------------------------------------------------- SQL injection
CREATE OR REPLACE FUNCTION fn_find_rooms_unsafe(p_amenity TEXT)
RETURNS TABLE (ws_code VARCHAR, room_name VARCHAR) LANGUAGE plpgsql AS $$
BEGIN
  RETURN QUERY EXECUTE 'SELECT w.ws_code, r.room_name FROM room r JOIN workspace w USING (workspace_id)
      JOIN workspace_amenity wa USING (workspace_id) JOIN amenity a USING (amenity_id)
      WHERE w.status = ''ACTIVE'' AND a.amenity_code = ''' || p_amenity || '''';
END $$;
CREATE OR REPLACE FUNCTION fn_find_rooms_safe(p_amenity TEXT)
RETURNS TABLE (ws_code VARCHAR, room_name VARCHAR) LANGUAGE plpgsql AS $$
BEGIN
  RETURN QUERY EXECUTE 'SELECT w.ws_code, r.room_name FROM room r JOIN workspace w USING (workspace_id)
      JOIN workspace_amenity wa USING (workspace_id) JOIN amenity a USING (amenity_id)
      WHERE w.status = ''ACTIVE'' AND a.amenity_code = $1' USING p_amenity;
END $$;
REVOKE ALL ON FUNCTION fn_find_rooms_unsafe(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_find_rooms_safe(TEXT) TO p3_employee;

\echo '--- normal search: rooms with PROJECTOR'
SELECT * FROM fn_find_rooms_safe('PROJECTOR');
\echo '--- UNION-based injection on the UNSAFE function: dumps employee e-mails'
SELECT * FROM fn_find_rooms_unsafe($$x' UNION SELECT emp_code, email FROM employee --$$) LIMIT 5;
\echo '--- same payload on the SAFE function -> 0 rows'
SELECT * FROM fn_find_rooms_safe($$x' UNION SELECT emp_code, email FROM employee --$$);
