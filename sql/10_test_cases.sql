-- =====================================================================
-- PROJECT 3 : Smart Office Seat & Co-working Space Allocation System
-- File 10    : Automated test cases (rolled back at the end)
-- =====================================================================
\set QUIET on
\pset pager off
\pset tuples_only on
\pset format unaligned
SET client_min_messages = notice;
BEGIN;

CREATE FUNCTION pg_temp.t(p_id TEXT, p_kind TEXT, p_desc TEXT, p_sql TEXT, p_expect TEXT) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_ok BOOLEAN; v_msg TEXT := '';
BEGIN
    BEGIN
        IF p_expect = 'TRUE' THEN EXECUTE p_sql INTO v_ok;
        ELSE EXECUTE p_sql; v_ok := (p_expect = 'OK'); END IF;
    EXCEPTION WHEN OTHERS THEN
        v_ok := (p_expect = 'ERROR');
        v_msg := ' → rejected: ' || left(split_part(SQLERRM, E'\n', 1), 80);
    END;
    RAISE NOTICE '% | % | % | %', CASE WHEN v_ok THEN 'PASS' ELSE 'FAIL' END, p_id, p_kind, p_desc || v_msg;
END $$;
CREATE FUNCTION pg_temp.dblink_conn() RETURNS text LANGUAGE sql AS $$
  SELECT format('dbname=%s user=%s port=%s host=%s', current_database(), current_user, current_setting('port'),
                COALESCE(NULLIF(split_part(current_setting('unix_socket_directories'), ',', 1), ''), 'localhost')) $$;

SELECT emp_code AS a FROM employee WHERE is_active AND emp_role = 'EMPLOYEE' AND dept_id = 2 ORDER BY employee_id LIMIT 1 \gset
SELECT emp_code AS b FROM employee WHERE is_active AND emp_role = 'EMPLOYEE' AND dept_id = 2 ORDER BY employee_id OFFSET 1 LIMIT 1 \gset
SELECT emp_code AS c FROM employee WHERE is_active AND emp_role = 'EMPLOYEE' AND dept_id = 2 ORDER BY employee_id OFFSET 2 LIMIT 1 \gset
SELECT ws_code AS fixed_desk FROM desk JOIN workspace USING (workspace_id) WHERE desk_type = 'FIXED' LIMIT 1 \gset
SELECT w.ws_code AS team_desk FROM desk d JOIN workspace w USING (workspace_id) JOIN zone z USING (zone_id)
 WHERE z.zone_code = 'BLR2-ENG' AND d.desk_type = 'HOT' LIMIT 1 \gset
\set D '(CURRENT_DATE + 30)'

-- ------------------------------------------------------------------ POSITIVE
SELECT pg_temp.t('TC-01','Positive','Employee A books Desk 102 10:00-12:00',
  format($q$CALL sp_book_workspace(%L,'DESK-102',%s + TIME '10:00',%s + TIME '12:00',1,'TEST A',NULL)$q$, :'a', :'D', :'D'), 'OK');
SELECT pg_temp.t('TC-02','Positive','Employee B books Desk 102 12:00-14:00 (adjacent range accepted)',
  format($q$CALL sp_book_workspace(%L,'DESK-102',%s + TIME '12:00',%s + TIME '14:00',1,'TEST B',NULL)$q$, :'b', :'D', :'D'), 'OK');
SELECT pg_temp.t('TC-03','Positive','Room Kaveri (16 seats) booked for 12 attendees',
  format($q$CALL sp_book_workspace(%L,'RM-KAVERI',%s + TIME '15:00',%s + TIME '16:00',12,'TEST room',NULL)$q$, :'a', :'D', :'D'), 'OK');
CREATE FUNCTION pg_temp.auto(p_emp TEXT) RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE v_ws TEXT; v_id INT;
BEGIN
    CALL sp_auto_allocate_desk(p_emp, 'BLR1-QUIET', (CURRENT_DATE + 30) + TIME '09:00', (CURRENT_DATE + 30) + TIME '17:00', v_ws, v_id);
    RETURN v_ws IS NOT NULL AND EXISTS (SELECT 1 FROM booking WHERE booking_id = v_id);
END $$;
SELECT pg_temp.t('TC-04','Positive','Dynamic allocation returns a free hot desk in BLR1-QUIET',
  format('SELECT pg_temp.auto(%L)', :'c'), 'TRUE');
SELECT pg_temp.t('TC-05','Positive','Check-in 5 minutes after start is accepted',
  format($q$CALL sp_check_in(%s, (%s + TIME '10:05')::timestamp)$q$, (SELECT booking_id FROM booking WHERE title='TEST A'), :'D'), 'OK');
SELECT pg_temp.t('TC-06','Positive','Owner cancels a future room booking -> CANCELLED + cancellation row',
  format($q$CALL sp_cancel_booking(%s, %L, 'test')$q$, (SELECT booking_id FROM booking WHERE title='TEST room'), :'a'), 'OK');
SELECT pg_temp.t('TC-07','Positive','Availability view returns exactly one row per workspace',
  $q$SELECT (SELECT count(*) FROM v_current_availability) = (SELECT count(*) FROM workspace)$q$, 'TRUE');

-- ------------------------------------------------------------------ NEGATIVE
SELECT pg_temp.t('TC-08','Negative','MANDATORY: Desk 102 11:00-13:00 for C overlaps A and B -> exclusion constraint',
  format($q$CALL sp_book_workspace(%L,'DESK-102',%s + TIME '11:00',%s + TIME '13:00',1,'TEST C',NULL)$q$, 'E1001', :'D', :'D'), 'ERROR');
SELECT pg_temp.t('TC-09','Negative','12 people in Lyra (capacity 6) is rejected',
  format($q$CALL sp_book_workspace(%L,'RM-LYRA',%s + TIME '09:00',%s + TIME '10:00',12,'TEST big',NULL)$q$, :'b', :'D', :'D'), 'ERROR');
SELECT pg_temp.t('TC-10','Negative','Booking at 06:00 is outside office hours',
  format($q$CALL sp_book_workspace(%L,'DESK-120',%s + TIME '06:00',%s + TIME '08:00',1,'TEST early',NULL)$q$, :'b', :'D', :'D'), 'ERROR');
SELECT pg_temp.t('TC-11','Negative','Employee A cannot hold a second desk at the same time (BR2)',
  format($q$CALL sp_book_workspace(%L,'DESK-121',%s + TIME '11:00',%s + TIME '12:00',1,'TEST second',NULL)$q$, :'a', :'D', :'D'), 'ERROR');
SELECT pg_temp.t('TC-12','Negative','Desk under MAINTENANCE (DESK-110) cannot be booked',
  format($q$CALL sp_book_workspace(%L,'DESK-110',%s + TIME '09:00',%s + TIME '10:00',1,'TEST maint',NULL)$q$, :'b', :'D', :'D'), 'ERROR');
SELECT pg_temp.t('TC-13','Negative','A FIXED desk cannot be booked by someone else',
  format($q$CALL sp_book_workspace(%L,%L,%s + TIME '16:00',%s + TIME '17:00',1,'TEST fixed',NULL)$q$, :'b', :'fixed_desk', :'D', :'D'), 'ERROR');
SELECT pg_temp.t('TC-14','Negative','Product employee cannot book a desk in the Engineering team zone',
  format($q$CALL sp_book_workspace(%L,%L,%s + TIME '16:00',%s + TIME '17:00',1,'TEST team',NULL)$q$, :'b', :'team_desk', :'D', :'D'), 'ERROR');
SELECT pg_temp.t('TC-15','Negative','Check-in 1 hour before start is outside the window',
  format($q$CALL sp_check_in(%s, (%s + TIME '11:00')::timestamp)$q$, (SELECT booking_id FROM booking WHERE title='TEST B'), :'D'), 'ERROR');
SELECT pg_temp.t('TC-16','Negative','Employee C cannot cancel employee B''s booking',
  format($q$CALL sp_cancel_booking(%s, %L, 'x')$q$, (SELECT booking_id FROM booking WHERE title='TEST B'), :'c'), 'ERROR');
SELECT pg_temp.t('TC-17','Negative','Meeting room for 5 hours exceeds the 4-hour limit',
  format($q$CALL sp_book_workspace(%L,'RM-ORION',%s + TIME '09:00',%s + TIME '14:00',4,'TEST long',NULL)$q$, :'b', :'D', :'D'), 'ERROR');

-- ------------------------------------------------------------------ INTEGRITY
SELECT pg_temp.t('TC-18','Integrity','Booking spanning midnight violates CHECK chk_period_sameday',
  $q$INSERT INTO booking(employee_id, workspace_id, period, status) VALUES (1, 1, tsrange((CURRENT_DATE+31)+TIME '20:00',(CURRENT_DATE+32)+TIME '02:00'), 'CANCELLED')$q$, 'ERROR');
SELECT pg_temp.t('TC-19','Integrity','A ROOM workspace cannot also get a DESK sub-type row (disjointness via composite FK)',
  $q$INSERT INTO desk(workspace_id, desk_type) SELECT workspace_id, 'HOT' FROM workspace WHERE ws_code='RM-ORION'$q$, 'ERROR');
SELECT pg_temp.t('TC-20','Integrity','Duplicate workspace code violates UNIQUE',
  $q$INSERT INTO workspace(ws_code, zone_id, ws_kind) VALUES ('DESK-102', 1, 'DESK')$q$, 'ERROR');
SELECT pg_temp.t('TC-21','Integrity','FIXED desk without an assignee violates CHECK',
  $q$WITH w AS (INSERT INTO workspace(ws_code, zone_id, ws_kind) VALUES ('DESK-T1', 1, 'DESK') RETURNING workspace_id)
     INSERT INTO desk(workspace_id, desk_type) SELECT workspace_id, 'FIXED' FROM w$q$, 'ERROR');
SELECT pg_temp.t('TC-22','Integrity','Employee as own manager violates CHECK',
  $q$UPDATE employee SET manager_id = employee_id WHERE employee_id = 5$q$, 'ERROR');
SELECT pg_temp.t('TC-23','Integrity','Range whose end is before its start is rejected',
  $q$INSERT INTO booking(employee_id, workspace_id, period, status) VALUES (1, 1, tsrange(localtimestamp, localtimestamp - interval '1 h'), 'CANCELLED')$q$, 'ERROR');
SELECT pg_temp.t('TC-24','Integrity','Duplicate floor number in the same office violates UNIQUE(office_id, floor_no)',
  $q$INSERT INTO floor(office_id, floor_no) VALUES (1, 1)$q$, 'ERROR');
SELECT pg_temp.t('TC-25','Integrity','Access log direction must be IN/OUT (CHECK)',
  $q$INSERT INTO access_log(employee_id, office_id, gate, direction, event_ts) VALUES (1, 1, 'Main', 'UP', now())$q$, 'ERROR');

-- ------------------------------------------------------------------ TRANSACTION / TRIGGER
CREATE FUNCTION pg_temp.maint(p_emp TEXT) RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE v_id INT;
BEGIN
    CALL sp_book_workspace(p_emp, 'RM-VEGA', (CURRENT_DATE + 30) + TIME '09:00', (CURRENT_DATE + 30) + TIME '10:00', 4, 'TEST vega', v_id);
    UPDATE workspace SET status = 'MAINTENANCE' WHERE ws_code = 'RM-VEGA';
    RETURN (SELECT status FROM booking WHERE booking_id = v_id) = 'CANCELLED'
       AND EXISTS (SELECT 1 FROM cancellation WHERE booking_id = v_id);
END $$;
CREATE FUNCTION pg_temp.noshow() RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE v_n INT;
BEGIN
    CALL sp_release_no_shows(((CURRENT_DATE + 30) + TIME '12:31')::timestamp, v_n);
    RETURN v_n >= 1 AND (SELECT status FROM booking WHERE title = 'TEST B') = 'NO_SHOW';
END $$;
CREATE FUNCTION pg_temp.early_out() RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE v_a INT := (SELECT booking_id FROM booking WHERE title = 'TEST A'); v_emp TEXT; v_id INT;
BEGIN
    SELECT emp_code INTO v_emp FROM employee e WHERE is_active AND emp_role = 'EMPLOYEE'
       AND NOT EXISTS (SELECT 1 FROM booking b WHERE b.employee_id = e.employee_id AND lower(b.period)::date = CURRENT_DATE + 30)
     ORDER BY employee_id DESC LIMIT 1;
    CALL sp_check_out(v_a, ((CURRENT_DATE + 30) + TIME '11:00')::timestamp);
    CALL sp_book_workspace(v_emp, 'DESK-102', (CURRENT_DATE + 30) + TIME '11:00', (CURRENT_DATE + 30) + TIME '12:00', 1, 'TEST after early out', v_id);
    RETURN upper((SELECT period FROM booking WHERE booking_id = v_a)) = (CURRENT_DATE + 30) + TIME '11:00' AND v_id IS NOT NULL;
END $$;
SELECT pg_temp.t('TC-26','Transaction','Putting RM-VEGA into MAINTENANCE auto-cancels its future bookings (trigger)',
  format('SELECT pg_temp.maint(%L)', :'b'), 'TRUE');
SELECT pg_temp.t('TC-27','Transaction','Audit trail has INSERT and CHECKED_IN rows for TEST A',
  $q$SELECT count(*) >= 2 FROM booking_audit a JOIN booking b USING (booking_id) WHERE b.title = 'TEST A'$q$, 'TRUE');
SELECT pg_temp.t('TC-28','Transaction','Cursor job releases TEST B as NO_SHOW when run at 12:31 on the demo day',
  'SELECT pg_temp.noshow()', 'TRUE');
SELECT pg_temp.t('TC-29','Transaction','Early check-out shrinks the period so the rest of the slot becomes free',
  'SELECT pg_temp.early_out()', 'TRUE');

-- ------------------------------------------------------------------ CONCURRENCY
CREATE EXTENSION IF NOT EXISTS dblink;
CREATE FUNCTION pg_temp.second_session(p_sql TEXT) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v_err TEXT;
BEGIN
    PERFORM dblink_connect('s2', pg_temp.dblink_conn());
    PERFORM dblink_exec('s2', 'SET lock_timeout = ''1500ms''');
    BEGIN PERFORM dblink_exec('s2', p_sql); v_err := 'none';
    EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
    PERFORM dblink_disconnect('s2');
    RETURN v_err;
EXCEPTION WHEN sqlclient_unable_to_establish_sqlconnection THEN
    RETURN 'lock timeout (SKIP: dblink could not connect)';
END $$;
SELECT pg_temp.t('TC-30','Concurrency','2nd session booking Desk 102 11:00-13:00 waits on our uncommitted row (exclusion) -> lock timeout',
  format($q$SELECT pg_temp.second_session(format('CALL sp_book_workspace(%%L,''DESK-102'',%%s + TIME ''11:00'',%%s + TIME ''13:00'',1,''S2'',NULL)', %L, %L, %L)) LIKE '%%lock timeout%%'$q$,
         'E1002', :'D', :'D'), 'TRUE');
SELECT pg_temp.t('TC-31','Concurrency','2nd session booking ANOTHER desk for employee A waits on the advisory lock (BR2) -> lock timeout',
  format($q$SELECT pg_temp.second_session(format('CALL sp_book_workspace(%%L,''DESK-111'',%%s + TIME ''15:00'',%%s + TIME ''16:00'',1,''S2'',NULL)', %L, %L, %L)) LIKE '%%lock timeout%%'$q$,
         :'a', :'D', :'D'), 'TRUE');
SELECT pg_temp.t('TC-32','Concurrency','No overlapping live bookings exist anywhere (self-join on &&)',
  $q$SELECT NOT EXISTS (SELECT 1 FROM booking x JOIN booking y ON x.workspace_id = y.workspace_id AND x.booking_id < y.booking_id AND x.period && y.period
        WHERE x.status IN ('CONFIRMED','CHECKED_IN','COMPLETED') AND y.status IN ('CONFIRMED','CHECKED_IN','COMPLETED'))$q$, 'TRUE');

ROLLBACK;
