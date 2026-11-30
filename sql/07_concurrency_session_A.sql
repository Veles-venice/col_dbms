-- =====================================================================
-- PROJECT 3 : Concurrency demo – SESSION A   (start SESSION B ~1 s later)
-- All demo bookings are on CURRENT_DATE + 21.
-- Part 1  Desk 102: A 10-12 vs B 11-13 – B WAITS, then fails when A commits
-- Part 2  same race, but A rolls back – B waits, then SUCCEEDS
-- Part 3  deadlock: A desk->room, B room->desk
-- Part 4  two dynamic desk allocations in the same zone – B skips the desk A took
-- =====================================================================
\pset pager off
\set D '(CURRENT_DATE + 21)'
DELETE FROM booking_audit WHERE booking_id IN (SELECT booking_id FROM booking WHERE lower(period)::date = CURRENT_DATE + 21);
DELETE FROM booking WHERE lower(period)::date = CURRENT_DATE + 21;
SELECT emp_code AS e1 FROM employee WHERE is_active AND emp_role='EMPLOYEE' AND dept_id <> 4 ORDER BY employee_id OFFSET 10 LIMIT 1 \gset
SELECT emp_code AS e3 FROM employee WHERE is_active AND emp_role='EMPLOYEE' AND dept_id <> 4 ORDER BY employee_id OFFSET 12 LIMIT 1 \gset
SELECT emp_code AS e5 FROM employee WHERE is_active AND emp_role='EMPLOYEE' AND dept_id <> 4 ORDER BY employee_id OFFSET 14 LIMIT 1 \gset
SELECT emp_code AS e7 FROM employee WHERE is_active AND emp_role='EMPLOYEE' AND dept_id <> 4 ORDER BY employee_id OFFSET 16 LIMIT 1 \gset

\echo '==== PART 1: A books Desk 102 10:00-12:00 and holds the transaction open ===='
-- t=0  A1
BEGIN;
CALL sp_book_workspace(:'e1', 'DESK-102', :D + TIME '10:00', :D + TIME '12:00', 1, 'CC-DEMO A', NULL);
SELECT pg_sleep(4);
-- t=4  A2
COMMIT;
\echo 'A: committed Desk 102 10-12'

\echo '==== PART 2: A books Desk 105 10:00-12:00, then changes its mind (ROLLBACK) ===='
-- t=4  A3
BEGIN;
CALL sp_book_workspace(:'e3', 'DESK-105', :D + TIME '10:00', :D + TIME '12:00', 1, 'CC-DEMO A2', NULL);
SELECT pg_sleep(3);
-- t=7  A4
ROLLBACK;
\echo 'A: rolled back – B''s waiting insert can now succeed'

\echo '==== PART 3: deadlock – A locks DESK-106 then RM-NOVA ===='
-- t=7  A5
BEGIN;
CALL sp_book_workspace(:'e5', 'DESK-106', :D + TIME '14:00', :D + TIME '16:00', 1, 'CC-DEMO A3 desk', NULL);
SELECT pg_sleep(2);
-- t=9  A6  (B holds RM-NOVA for the same slot -> wait -> cycle)
CALL sp_book_workspace(:'e5', 'RM-NOVA', :D + TIME '14:00', :D + TIME '15:00', 3, 'CC-DEMO A3 room', NULL);
ROLLBACK;
\echo 'A: part 3 finished – if "deadlock detected" appears above A was the victim, otherwise A got a BOOKING_CONFLICT after B'

\echo '==== PART 4: concurrent dynamic allocation in zone BLR1-QUIET ===='
SELECT pg_sleep(1);
-- t=11.5 A7
BEGIN;
CALL sp_auto_allocate_desk(:'e7', 'BLR1-QUIET', :D + TIME '09:00', :D + TIME '17:00', NULL, NULL);
SELECT pg_sleep(3);
COMMIT;
\echo 'A: final demo bookings'
SELECT e.emp_code, w.ws_code, b.period, b.title FROM booking b JOIN employee e USING (employee_id) JOIN workspace w USING (workspace_id)
WHERE lower(b.period)::date = CURRENT_DATE + 21 ORDER BY w.ws_code, lower(b.period);
