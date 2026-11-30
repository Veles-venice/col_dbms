-- =====================================================================
-- PROJECT 3 : Smart Office Seat & Co-working Space Allocation System
-- File 06    : Transaction scenarios – COMMIT / ROLLBACK / SAVEPOINT  (CO3)
-- ERROR lines are EXPECTED (negative demonstrations). Re-runnable.
-- Demo bookings use CURRENT_DATE + 20 (outside the seed range) and titles 'DEMO%'.
-- =====================================================================
\pset pager off
\set D '(CURRENT_DATE + 20)'

BEGIN;
DELETE FROM booking_audit WHERE booking_id IN (SELECT booking_id FROM booking WHERE title LIKE 'DEMO%' OR title = 'Auto-allocated');
DELETE FROM booking WHERE title LIKE 'DEMO%' OR title = 'Auto-allocated';      -- cancellations cascade
UPDATE workspace SET status = 'ACTIVE' WHERE ws_code = 'RM-VEGA';
COMMIT;

SELECT emp_code AS a FROM employee e WHERE is_active AND emp_role = 'EMPLOYEE' ORDER BY employee_id LIMIT 1 \gset
SELECT emp_code AS b FROM employee e WHERE is_active AND emp_role = 'EMPLOYEE' ORDER BY employee_id OFFSET 1 LIMIT 1 \gset
SELECT emp_code AS c FROM employee e WHERE is_active AND emp_role = 'EMPLOYEE' ORDER BY employee_id OFFSET 2 LIMIT 1 \gset
SELECT emp_code AS fm FROM employee WHERE emp_role = 'FACILITY_MGR' ORDER BY employee_id LIMIT 1 \gset

-- =====================================================================
\echo '#### T1  MANDATORY CHALLENGE – Desk 102 assigned to employee A 10:00-12:00 (COMMIT)'
-- =====================================================================
BEGIN;
CALL sp_book_workspace(:'a', 'DESK-102', :D + TIME '10:00', :D + TIME '12:00', 1, 'DEMO A', NULL);
COMMIT;

\echo '#### T2  Employee B asks for Desk 102 11:00-13:00 -> exclusion constraint -> ROLLBACK'
BEGIN;
CALL sp_book_workspace(:'b', 'DESK-102', :D + TIME '11:00', :D + TIME '13:00', 1, 'DEMO B overlap', NULL);   -- ERROR
ROLLBACK;

\echo '#### T3  Employee B takes Desk 102 12:00-14:00 instead (adjacent, half-open ranges) -> COMMIT'
BEGIN;
CALL sp_book_workspace(:'b', 'DESK-102', :D + TIME '12:00', :D + TIME '14:00', 1, 'DEMO B', NULL);
COMMIT;
SELECT e.emp_code, w.ws_code, b.period, b.status FROM booking b JOIN employee e USING (employee_id) JOIN workspace w USING (workspace_id)
WHERE w.ws_code = 'DESK-102' AND lower(b.period)::date = :D ORDER BY lower(b.period);

-- =====================================================================
\echo '#### T4  SAVEPOINT – desk kept, failed room step undone, bigger room booked instead'
-- =====================================================================
BEGIN;
CALL sp_book_workspace(:'c', 'DESK-103', :D + TIME '09:00', :D + TIME '17:00', 1, 'DEMO C desk', NULL);
SAVEPOINT room_step;
CALL sp_book_workspace(:'c', 'RM-LYRA', :D + TIME '14:00', :D + TIME '15:00', 10, 'DEMO C workshop', NULL);   -- ERROR: capacity 6
ROLLBACK TO SAVEPOINT room_step;
CALL sp_book_workspace(:'c', 'RM-KAVERI', :D + TIME '14:00', :D + TIME '15:00', 10, 'DEMO C workshop', NULL);  -- capacity 16
COMMIT;
SELECT w.ws_code, b.period, b.attendees, b.title FROM booking b JOIN workspace w USING (workspace_id) WHERE b.title LIKE 'DEMO C%';

-- =====================================================================
\echo '#### T5  BR2 – employee C cannot hold a second desk at the same time (trigger + advisory lock) -> ROLLBACK'
-- =====================================================================
BEGIN;
CALL sp_book_workspace(:'c', 'DESK-104', :D + TIME '11:00', :D + TIME '12:00', 1, 'DEMO C second desk', NULL);   -- ERROR
ROLLBACK;

-- =====================================================================
\echo '#### T6  Check-in, early check-out frees the rest of the slot -> another employee books it (COMMIT)'
-- =====================================================================
SELECT booking_id AS bka FROM booking WHERE title = 'DEMO A' \gset
BEGIN;
CALL sp_check_in(:bka, (:D + TIME '10:05')::timestamp);
CALL sp_check_out(:bka, (:D + TIME '11:00')::timestamp);                       -- A leaves an hour early
SELECT emp_code AS d FROM employee WHERE is_active AND emp_role = 'EMPLOYEE' ORDER BY employee_id OFFSET 3 LIMIT 1 \gset
CALL sp_book_workspace(:'d', 'DESK-102', :D + TIME '11:00', :D + TIME '12:00', 1, 'DEMO D hour', NULL);
COMMIT;
SELECT e.emp_code, b.period, b.status, b.checked_in_at, b.checked_out_at FROM booking b JOIN employee e USING (employee_id)
JOIN workspace w USING (workspace_id) WHERE w.ws_code = 'DESK-102' AND lower(b.period)::date = :D ORDER BY lower(b.period);

-- =====================================================================
\echo '#### T7  Room put into MAINTENANCE -> its future bookings are cancelled by trigger (then re-activated)'
-- =====================================================================
BEGIN;
CALL sp_book_workspace(:'a', 'RM-VEGA', :D + TIME '15:00', :D + TIME '16:00', 8, 'DEMO Vega review', NULL);
UPDATE workspace SET status = 'MAINTENANCE' WHERE ws_code = 'RM-VEGA';
SELECT b.title, b.status, c.reason FROM booking b LEFT JOIN cancellation c USING (booking_id) WHERE b.title = 'DEMO Vega review';
UPDATE workspace SET status = 'ACTIVE' WHERE ws_code = 'RM-VEGA';
COMMIT;

-- =====================================================================
\echo '#### T8  Dynamic allocation – best free hot desk in BLR1-HOT for employee B (COMMIT)'
-- =====================================================================
BEGIN;
CALL sp_auto_allocate_desk(:'b', 'BLR1-HOT', :D + TIME '15:00', :D + TIME '18:00', NULL, NULL);
COMMIT;

-- =====================================================================
\echo '#### T9  Cursor procedure releases no-shows (simulated time = demo day 11:00), then ROLLBACK'
-- =====================================================================
BEGIN;
CALL sp_release_no_shows((:D + TIME '11:00')::timestamp, NULL);
SELECT w.ws_code, b.title, b.status FROM booking b JOIN workspace w USING (workspace_id) WHERE b.title LIKE 'DEMO%' ORDER BY lower(b.period);
ROLLBACK;
