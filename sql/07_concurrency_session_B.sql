-- =====================================================================
-- PROJECT 3 : Concurrency demo – SESSION B   (start ~1 s after SESSION A)
-- =====================================================================
\pset pager off
\set D '(CURRENT_DATE + 21)'
SELECT emp_code AS e2 FROM employee WHERE is_active AND emp_role='EMPLOYEE' AND dept_id <> 4 ORDER BY employee_id OFFSET 11 LIMIT 1 \gset
SELECT emp_code AS e4 FROM employee WHERE is_active AND emp_role='EMPLOYEE' AND dept_id <> 4 ORDER BY employee_id OFFSET 13 LIMIT 1 \gset
SELECT emp_code AS e6 FROM employee WHERE is_active AND emp_role='EMPLOYEE' AND dept_id <> 4 ORDER BY employee_id OFFSET 15 LIMIT 1 \gset
SELECT emp_code AS e8 FROM employee WHERE is_active AND emp_role='EMPLOYEE' AND dept_id <> 4 ORDER BY employee_id OFFSET 17 LIMIT 1 \gset

\echo '==== PART 1 ===='
-- t=1  B1  overlapping request: the exclusion constraint sees A's UNCOMMITTED row and WAITS for A
BEGIN;
SELECT clock_timestamp() AS b_waiting_since;
CALL sp_book_workspace(:'e2', 'DESK-102', :D + TIME '11:00', :D + TIME '13:00', 1, 'CC-DEMO B', NULL);
-- t=4  A committed -> "conflicting key value violates exclusion constraint" -> BOOKING_CONFLICT
ROLLBACK;
SELECT clock_timestamp() AS b_done;

\echo '==== PART 2 ===='
SELECT pg_sleep(0.5);
-- t=4.5 B2  waits again – but this time A rolls back at t=7
BEGIN;
CALL sp_book_workspace(:'e4', 'DESK-105', :D + TIME '11:00', :D + TIME '13:00', 1, 'CC-DEMO B2', NULL);
COMMIT;
\echo 'B: Desk 105 11-13 committed after A rolled back'

\echo '==== PART 3 ===='
SELECT pg_sleep(0.5);
-- t=7.5 B3  room first ...
BEGIN;
CALL sp_book_workspace(:'e6', 'RM-NOVA', :D + TIME '14:00', :D + TIME '15:00', 3, 'CC-DEMO B3 room', NULL);
SELECT pg_sleep(2);
-- t=9.5 B4  ... then the desk A holds -> deadlock cycle -> one session is aborted after deadlock_timeout (1 s)
CALL sp_book_workspace(:'e6', 'DESK-106', :D + TIME '15:00', :D + TIME '17:00', 1, 'CC-DEMO B3 desk', NULL);
ROLLBACK;

\echo '==== PART 4 ===='
SELECT pg_sleep(2);
-- t=12.5 B5  same zone, same time: B first tries the desk A just took (uncommitted), waits,
--            gets exclusion_violation when A commits, and the procedure moves on to the next desk.
BEGIN;
CALL sp_auto_allocate_desk(:'e8', 'BLR1-QUIET', :D + TIME '09:00', :D + TIME '17:00', NULL, NULL);
COMMIT;
