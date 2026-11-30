-- =====================================================================
-- PROJECT 3 : Smart Office Seat & Co-working Space Allocation System
-- File 05    : Complex SQL query set                                (CO2)
-- =====================================================================
\pset pager off
\pset null '—'
\set T1 '((CURRENT_DATE + 1) + TIME ''14:00'')'
\set T2 '((CURRENT_DATE + 1) + TIME ''16:00'')'

\echo '== Q1  Rooms with capacity >= 20 that are FREE tomorrow 14:00-16:00 (range overlap operator &&)'
SELECT w.ws_code, r.room_name, r.capacity, o.office_code
FROM room r JOIN workspace w USING (workspace_id) JOIN zone z USING (zone_id) JOIN floor f USING (floor_id) JOIN office o USING (office_id)
WHERE r.capacity >= 20 AND w.status = 'ACTIVE'
  AND NOT EXISTS (SELECT 1 FROM booking b WHERE b.workspace_id = w.workspace_id
                   AND b.status IN ('CONFIRMED','CHECKED_IN') AND b.period && tsrange(:T1, :T2))
ORDER BY r.capacity;

\echo '== Q2  PEAK booking hours – concurrent live bookings per hour of day (generate_series CROSS JOIN + RANK)'
WITH hours AS (SELECT generate_series(7, 21) AS h),
     load AS (
  SELECT h.h AS hour_of_day, count(*) AS bookings_x_days
  FROM hours h CROSS JOIN LATERAL (
       SELECT 1 FROM booking b
       WHERE b.status IN ('COMPLETED','CHECKED_IN') AND lower(b.period) >= CURRENT_DATE - 28
         AND b.period && tsrange(lower(b.period)::date + make_time(h.h, 0, 0), lower(b.period)::date + make_time(h.h, 59, 59))) x
  GROUP BY h.h)
SELECT hour_of_day, ROUND(bookings_x_days / 20.0, 1) AS avg_concurrent_per_working_day,
       RANK() OVER (ORDER BY bookings_x_days DESC) AS peak_rank
FROM load ORDER BY hour_of_day;

\echo '== Q3  Rank ZONES by utilisation (RANK and DENSE_RANK within each zone type)'
SELECT zone_code, zone_type, workspaces, avg_utilization_pct,
       RANK()       OVER (ORDER BY avg_utilization_pct DESC)                        AS overall_rank,
       DENSE_RANK() OVER (PARTITION BY zone_type ORDER BY avg_utilization_pct DESC) AS rank_in_type
FROM v_zone_utilization_30d ORDER BY overall_rank;

\echo '== Q4  Employees with reservations but NO check-in (no-shows) in the last 30 days – and no badge swipe that day'
SELECT e.emp_code, e.full_name, d.dept_code, count(*) AS no_shows,
       count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM access_log a WHERE a.employee_id = b.employee_id
                                           AND a.direction = 'IN' AND a.event_ts::date = lower(b.period)::date)) AS not_even_in_building
FROM booking b JOIN employee e USING (employee_id) JOIN department d USING (dept_id)
WHERE b.status = 'NO_SHOW' AND lower(b.period) >= CURRENT_DATE - 30
GROUP BY e.emp_code, e.full_name, d.dept_code HAVING count(*) >= 2 ORDER BY no_shows DESC;

\echo '== Q5  Workspaces whose utilisation is BELOW the average of their kind (CTE + correlated comparison)'
WITH u AS (
  SELECT w.ws_code, w.ws_kind, fn_utilization_pct(w.workspace_id, CURRENT_DATE - 30, CURRENT_DATE - 1) AS util
  FROM workspace w WHERE w.status = 'ACTIVE')
SELECT ws_code, ws_kind, util, ROUND((SELECT AVG(util) FROM u u2 WHERE u2.ws_kind = u.ws_kind), 2) AS avg_of_kind
FROM u WHERE util < (SELECT AVG(util) FROM u u2 WHERE u2.ws_kind = u.ws_kind)
ORDER BY ws_kind, util LIMIT 20;

\echo '== Q6  CTE: DAILY occupancy per office and a 5-day moving average (window AVG ... ROWS)'
WITH daily AS (
  SELECT lower(b.period)::date AS day, o.office_code, count(DISTINCT b.employee_id) AS people
  FROM booking b JOIN workspace w USING (workspace_id) JOIN zone z USING (zone_id) JOIN floor f USING (floor_id) JOIN office o USING (office_id)
  WHERE b.status IN ('COMPLETED','CHECKED_IN') AND lower(b.period) >= CURRENT_DATE - 21
  GROUP BY 1, 2)
SELECT day, to_char(day, 'Dy') AS dow, office_code, people,
       ROUND(AVG(people) OVER (PARTITION BY office_code ORDER BY day ROWS BETWEEN 4 PRECEDING AND CURRENT ROW), 1) AS moving_avg_5d
FROM daily ORDER BY office_code, day;

\echo '== Q7  CTE: WEEKLY occupancy trend with week-over-week change (LAG)'
WITH weekly AS (
  SELECT date_trunc('week', lower(period))::date AS week, count(*) AS desk_days
  FROM booking b JOIN workspace w USING (workspace_id)
  WHERE w.ws_kind = 'DESK' AND b.status IN ('COMPLETED','CHECKED_IN') GROUP BY 1)
SELECT week, desk_days, desk_days - LAG(desk_days) OVER (ORDER BY week) AS change_vs_prev_week FROM weekly ORDER BY week;

\echo '== Q8  RECURSIVE CTE: reporting hierarchy below the Engineering head'
WITH RECURSIVE org AS (
  SELECT employee_id, full_name, manager_id, 0 AS depth, full_name::text AS path
  FROM employee WHERE manager_id IS NULL AND dept_id = 1
  UNION ALL
  SELECT e.employee_id, e.full_name, e.manager_id, o.depth + 1, o.path || ' > ' || e.full_name
  FROM employee e JOIN org o ON e.manager_id = o.employee_id)
SELECT depth, count(*) AS people, min(path) AS example_path FROM org GROUP BY depth ORDER BY depth;

\echo '== Q9  SELF-JOIN employee–manager: days on which a manager and >= 3 direct reports were all in the office'
SELECT m.full_name AS manager, lower(bm.period)::date AS day, count(DISTINCT r.employee_id) AS reports_present
FROM employee m
JOIN employee r ON r.manager_id = m.employee_id
JOIN booking bm ON bm.employee_id = m.employee_id AND bm.status = 'COMPLETED'
JOIN booking br ON br.employee_id = r.employee_id AND br.status = 'COMPLETED' AND lower(br.period)::date = lower(bm.period)::date
GROUP BY m.full_name, lower(bm.period)::date HAVING count(DISTINCT r.employee_id) >= 3
ORDER BY reports_present DESC, day DESC LIMIT 10;

\echo '== Q10 SET OPERATIONS: employees who worked from BOTH offices (INTERSECT) / booked rooms but never a desk (EXCEPT)'
SELECT e.emp_code, e.full_name FROM employee e WHERE e.employee_id IN (
  SELECT b.employee_id FROM booking b JOIN workspace w USING (workspace_id) JOIN zone z USING (zone_id) JOIN floor f USING (floor_id) WHERE f.office_id = 1 AND b.status = 'COMPLETED'
  INTERSECT
  SELECT b.employee_id FROM booking b JOIN workspace w USING (workspace_id) JOIN zone z USING (zone_id) JOIN floor f USING (floor_id) WHERE f.office_id = 2 AND b.status = 'COMPLETED')
ORDER BY 1 LIMIT 10;
SELECT count(*) AS room_only_bookers FROM (
  SELECT employee_id FROM booking JOIN workspace USING (workspace_id) WHERE ws_kind = 'ROOM'
  EXCEPT
  SELECT employee_id FROM booking JOIN workspace USING (workspace_id) WHERE ws_kind = 'DESK') x;
SELECT 'desk' AS kind, count(*) FROM booking JOIN workspace USING (workspace_id) WHERE ws_kind = 'DESK'
UNION ALL
SELECT 'room', count(*) FROM booking JOIN workspace USING (workspace_id) WHERE ws_kind = 'ROOM';

\echo '== Q11 FULL OUTER JOIN: badge-in days vs completed bookings (people in office without a desk, and desks used without a swipe)'
WITH swipes AS (SELECT DISTINCT employee_id, event_ts::date AS day FROM access_log WHERE direction = 'IN' AND granted),
     used   AS (SELECT DISTINCT employee_id, lower(period)::date AS day FROM booking b JOIN workspace w USING (workspace_id)
                WHERE w.ws_kind = 'DESK' AND b.status = 'COMPLETED')
SELECT CASE WHEN s.employee_id IS NULL THEN 'Desk used, no badge swipe'
            WHEN u.employee_id IS NULL THEN 'In office, no desk booked' END AS anomaly, count(*) AS cases
FROM swipes s FULL OUTER JOIN used u ON u.employee_id = s.employee_id AND u.day = s.day
WHERE s.employee_id IS NULL OR u.employee_id IS NULL GROUP BY 1;

\echo '== Q12 CROSS JOIN: amenity coverage matrix per zone (how many workspaces in each zone offer each amenity)'
SELECT z.zone_code, a.amenity_code, count(wa.workspace_id) AS workspaces_with_it
FROM zone z CROSS JOIN amenity a
LEFT JOIN workspace w ON w.zone_id = z.zone_id
LEFT JOIN workspace_amenity wa ON wa.workspace_id = w.workspace_id AND wa.amenity_id = a.amenity_id
WHERE a.amenity_code IN ('VC','DOCK','STANDDESK')
GROUP BY z.zone_code, a.amenity_code HAVING count(wa.workspace_id) > 0 ORDER BY z.zone_code, a.amenity_code;

\echo '== Q13 Correlated subquery: employees booking more often than their department average'
SELECT e.emp_code, e.full_name, d.dept_code,
       (SELECT count(*) FROM booking b WHERE b.employee_id = e.employee_id AND b.status = 'COMPLETED') AS my_bookings
FROM employee e JOIN department d USING (dept_id)
WHERE (SELECT count(*) FROM booking b WHERE b.employee_id = e.employee_id AND b.status = 'COMPLETED')
    > (SELECT count(*)::numeric / count(DISTINCT e2.employee_id) FROM employee e2 LEFT JOIN booking b2 ON b2.employee_id = e2.employee_id AND b2.status = 'COMPLETED'
        WHERE e2.dept_id = e.dept_id) * 1.5
ORDER BY my_bookings DESC LIMIT 10;

\echo '== Q14 LAG: idle gap between consecutive uses of the same meeting room (turnover analysis)'
SELECT ws_code, round(AVG(gap_min)) AS avg_idle_gap_min, count(*) AS turnovers
FROM (SELECT w.ws_code, EXTRACT(EPOCH FROM lower(b.period) - LAG(upper(b.period)) OVER (PARTITION BY b.workspace_id, lower(b.period)::date ORDER BY lower(b.period))) / 60 AS gap_min
      FROM booking b JOIN workspace w USING (workspace_id) WHERE w.ws_kind = 'ROOM' AND b.status = 'COMPLETED') g
WHERE gap_min IS NOT NULL GROUP BY ws_code ORDER BY avg_idle_gap_min LIMIT 10;

\echo '== Q15 ROLLUP: completed bookings by office and floor with sub-totals'
SELECT COALESCE(o.office_code,'ALL') AS office, COALESCE(f.floor_no::text,'ALL') AS floor, count(*) AS bookings
FROM booking b JOIN workspace w USING (workspace_id) JOIN zone z USING (zone_id) JOIN floor f USING (floor_id) JOIN office o USING (office_id)
WHERE b.status = 'COMPLETED' GROUP BY ROLLUP (o.office_code, f.floor_no) ORDER BY o.office_code NULLS LAST, f.floor_no NULLS LAST;

\echo '== Q16 Cancellation and late-cancellation rate per department (aggregate FILTER)'
SELECT d.dept_code, count(*) AS bookings, count(c.cancellation_id) AS cancelled,
       count(c.cancellation_id) FILTER (WHERE c.late_cancel) AS late_cancels,
       ROUND(100.0 * count(c.cancellation_id) / count(*), 1) AS cancel_pct
FROM booking b JOIN employee e USING (employee_id) JOIN department d USING (dept_id)
LEFT JOIN cancellation c USING (booking_id) GROUP BY d.dept_code ORDER BY cancel_pct DESC;

\echo '== Q17 GROUPING SETS: bookings by weekday and by zone type in one result'
SELECT to_char(lower(b.period), 'Dy') AS weekday, z.zone_type, count(*) AS bookings, GROUPING(z.zone_type) AS is_weekday_total
FROM booking b JOIN workspace w USING (workspace_id) JOIN zone z USING (zone_id)
WHERE b.status = 'COMPLETED'
GROUP BY GROUPING SETS ((to_char(lower(b.period), 'Dy')), (z.zone_type)) ORDER BY 4, 1, 2;

\echo '== Q18 Views and functions in action'
SELECT current_state, ws_kind, count(*) FROM v_current_availability GROUP BY 1, 2 ORDER BY 1, 2;
SELECT * FROM v_room_finder WHERE capacity >= 10 ORDER BY capacity;
SELECT * FROM fn_free_desks('BLR1-HOT', (CURRENT_DATE + 1) + TIME '10:00', (CURRENT_DATE + 1) + TIME '18:00') LIMIT 5;

\echo '== Q19 Index demo: GiST index on tsrange vs no index – 200 000 synthetic bookings'
BEGIN;
CREATE TEMP TABLE perf_booking AS
SELECT g AS id, (g % 500) + 1 AS ws, tsrange(localtimestamp::date - 400 + ((g / 500) % 800) * INTERVAL '12 hours',
                                            localtimestamp::date - 400 + ((g / 500) % 800) * INTERVAL '12 hours' + INTERVAL '8 hours') AS period
FROM generate_series(1, 200000) g;
ANALYZE perf_booking;
EXPLAIN ANALYZE SELECT count(*) FROM perf_booking WHERE ws = 42 AND period && tsrange(localtimestamp::date + TIME '10:00', localtimestamp::date + TIME '12:00');
CREATE INDEX idx_perf_gist ON perf_booking USING gist (ws, period);
ANALYZE perf_booking;
EXPLAIN ANALYZE SELECT count(*) FROM perf_booking WHERE ws = 42 AND period && tsrange(localtimestamp::date + TIME '10:00', localtimestamp::date + TIME '12:00');
ROLLBACK;
