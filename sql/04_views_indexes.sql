-- =====================================================================
-- PROJECT 3 : Smart Office Seat & Co-working Space Allocation System
-- File 04    : Views and indexes                                    (CO2)
-- =====================================================================

-- V1  Current availability of every desk and room (required by the brief)
CREATE OR REPLACE VIEW v_current_availability AS
SELECT w.workspace_id, w.ws_code, w.ws_kind, z.zone_code, z.zone_type, o.office_code, f.floor_no,
       COALESCE(r.capacity, 1) AS capacity,
       CASE WHEN w.status <> 'ACTIVE' THEN w.status
            WHEN cur.status = 'CHECKED_IN' THEN 'OCCUPIED'
            WHEN cur.status = 'CONFIRMED' THEN 'RESERVED'
            ELSE 'FREE' END                         AS current_state,
       e.full_name                                   AS current_user_name,
       upper(cur.period)                             AS busy_until,
       (SELECT min(lower(b2.period)) FROM booking b2 WHERE b2.workspace_id = w.workspace_id
          AND b2.status = 'CONFIRMED' AND lower(b2.period) > localtimestamp) AS next_booking_at
FROM workspace w
JOIN zone z USING (zone_id) JOIN floor f USING (floor_id) JOIN office o USING (office_id)
LEFT JOIN room r ON r.workspace_id = w.workspace_id
LEFT JOIN booking cur ON cur.workspace_id = w.workspace_id AND cur.status IN ('CONFIRMED','CHECKED_IN')
                     AND cur.period @> localtimestamp
LEFT JOIN employee e ON e.employee_id = cur.employee_id;

-- V2  Room finder: rooms with capacity and their amenities in one row
CREATE OR REPLACE VIEW v_room_finder AS
SELECT w.ws_code, r.room_name, r.room_type, r.capacity, o.office_code, f.floor_no,
       string_agg(a.amenity_code, ', ' ORDER BY a.amenity_code) AS amenities
FROM room r JOIN workspace w USING (workspace_id) JOIN zone z USING (zone_id) JOIN floor f USING (floor_id) JOIN office o USING (office_id)
LEFT JOIN workspace_amenity wa ON wa.workspace_id = w.workspace_id LEFT JOIN amenity a USING (amenity_id)
WHERE w.status = 'ACTIVE'
GROUP BY w.ws_code, r.room_name, r.room_type, r.capacity, o.office_code, f.floor_no;

-- V3  Reserved but never checked in (no-show list)
CREATE OR REPLACE VIEW v_no_shows AS
SELECT e.emp_code, e.full_name, d.dept_code, w.ws_code, lower(b.period) AS booked_start, b.status
FROM booking b JOIN employee e USING (employee_id) JOIN department d USING (dept_id) JOIN workspace w USING (workspace_id)
WHERE b.status = 'NO_SHOW' OR (b.status = 'CONFIRMED' AND lower(b.period) + INTERVAL '30 minutes' < localtimestamp);

-- V4  Zone utilisation over the last 30 days
CREATE OR REPLACE VIEW v_zone_utilization_30d AS
SELECT z.zone_code, z.zone_type, count(DISTINCT w.workspace_id) AS workspaces,
       ROUND(AVG(fn_utilization_pct(w.workspace_id, CURRENT_DATE - 30, CURRENT_DATE - 1)), 2) AS avg_utilization_pct
FROM zone z JOIN workspace w USING (zone_id) WHERE w.status = 'ACTIVE'
GROUP BY z.zone_code, z.zone_type;

-- V5  Today's schedule (public, no personal data beyond names)
CREATE OR REPLACE VIEW v_today_schedule AS
SELECT w.ws_code, w.ws_kind, lower(b.period)::time AS from_time, upper(b.period)::time AS to_time, b.status, b.title
FROM booking b JOIN workspace w USING (workspace_id)
WHERE lower(b.period)::date = CURRENT_DATE AND b.status IN ('CONFIRMED','CHECKED_IN','COMPLETED');

-- ------------------------------------------------------------------ INDEXES
-- The exclusion constraint already created a GiST index on (workspace_id, period).
ANALYZE;
\echo '---- EXPLAIN before index: "my bookings" for one employee ----'
EXPLAIN (COSTS OFF) SELECT * FROM booking WHERE employee_id = 25 AND lower(period) >= CURRENT_DATE - 7;

-- I1  employee's bookings by start time (expression index on lower(period))
CREATE INDEX idx_booking_emp_start ON booking (employee_id, (lower(period)));
-- I2  no-show release job: only CONFIRMED rows, ordered by start (partial expression index)
CREATE INDEX idx_booking_confirmed_start ON booking ((lower(period))) WHERE status = 'CONFIRMED';
-- I3  occupancy analytics by day
CREATE INDEX idx_booking_start_day ON booking (((lower(period))::date), status);
-- I4  presence reports from badge swipes
CREATE INDEX idx_access_emp_ts ON access_log (employee_id, event_ts);
-- I5  "rooms that have VC" – reverse lookup on the M:N table
CREATE INDEX idx_ws_amenity_amenity ON workspace_amenity (amenity_id, workspace_id);
-- I6  FK joins
CREATE INDEX idx_workspace_zone ON workspace (zone_id);
CREATE INDEX idx_employee_manager ON employee (manager_id);

ANALYZE;
\echo '---- EXPLAIN after index ----'
EXPLAIN (COSTS OFF) SELECT * FROM booking WHERE employee_id = 25 AND lower(period) >= CURRENT_DATE - 7;
\echo '---- The exclusion constraint''s GiST index answers overlap (&&) queries ----'
EXPLAIN (COSTS OFF) SELECT 1 FROM booking WHERE workspace_id = 5 AND period && tsrange(localtimestamp, localtimestamp + INTERVAL '2 hours');
