-- =====================================================================
-- PROJECT 3 : Smart Office Seat & Co-working Space Allocation System
-- File 09    : CO4 – star schema for occupancy analytics + ETL
-- Grain: one row per booking.     dim_date, dim_hour, dim_workspace, dim_employee
-- Plus an aggregate (summary) table refreshed by the same ETL.
-- =====================================================================
\pset pager off
CREATE SCHEMA IF NOT EXISTS dw;
SET client_min_messages = warning;
DROP TABLE IF EXISTS dw.fact_booking, dw.agg_daily_zone, dw.dim_date, dw.dim_hour, dw.dim_workspace, dw.dim_employee, dw.etl_run_log CASCADE;

CREATE TABLE dw.dim_date (date_key INT PRIMARY KEY, full_date DATE UNIQUE, day_name VARCHAR(10), iso_week SMALLINT,
                          month_name VARCHAR(10), year SMALLINT, is_weekend BOOLEAN);
CREATE TABLE dw.dim_hour (hour_key SMALLINT PRIMARY KEY, label VARCHAR(12), day_part VARCHAR(10));
CREATE TABLE dw.dim_workspace (workspace_key SERIAL PRIMARY KEY, workspace_id INT UNIQUE, ws_code VARCHAR(15), ws_kind VARCHAR(5),
                               sub_type VARCHAR(12), capacity SMALLINT, zone_code VARCHAR(12), zone_type VARCHAR(12),
                               floor_no SMALLINT, office_code VARCHAR(10), city VARCHAR(40));
CREATE TABLE dw.dim_employee (employee_key SERIAL PRIMARY KEY, employee_id INT UNIQUE, dept_code VARCHAR(10),
                              work_mode VARCHAR(10), emp_role VARCHAR(12));        -- no names: analytics is anonymised
CREATE TABLE dw.fact_booking (
    booking_id INT PRIMARY KEY,
    date_key INT REFERENCES dw.dim_date, hour_key SMALLINT REFERENCES dw.dim_hour,
    workspace_key INT REFERENCES dw.dim_workspace, employee_key INT REFERENCES dw.dim_employee,
    status VARCHAR(10), booked_hours NUMERIC(5,2), used_hours NUMERIC(5,2), attendees SMALLINT,
    seat_fill_pct NUMERIC(5,1), lead_time_days INT, is_no_show SMALLINT, is_cancelled SMALLINT, is_late_cancel SMALLINT);
CREATE TABLE dw.agg_daily_zone (full_date DATE, zone_code VARCHAR(12), bookings INT, used_hours NUMERIC(8,2), people INT,
                                PRIMARY KEY (full_date, zone_code));
CREATE TABLE dw.etl_run_log (run_id BIGSERIAL PRIMARY KEY, started_at TIMESTAMP, finished_at TIMESTAMP, fact_rows INT, status TEXT);

CREATE OR REPLACE PROCEDURE dw.sp_etl_refresh()
LANGUAGE plpgsql AS $$
DECLARE v_run BIGINT; v_rows INT;
BEGIN
    INSERT INTO dw.etl_run_log(started_at, status) VALUES (clock_timestamp(), 'RUNNING') RETURNING run_id INTO v_run;
    INSERT INTO dw.dim_date SELECT to_char(d,'YYYYMMDD')::int, d, to_char(d,'Dy'), EXTRACT(WEEK FROM d), to_char(d,'Mon'),
                                   EXTRACT(YEAR FROM d), EXTRACT(ISODOW FROM d) IN (6,7)
      FROM generate_series((SELECT min(lower(period))::date FROM booking), (SELECT max(lower(period))::date FROM booking), INTERVAL '1 day') d
      ON CONFLICT DO NOTHING;
    INSERT INTO dw.dim_hour SELECT h, lpad(h::text,2,'0') || ':00', CASE WHEN h < 12 THEN 'Morning' WHEN h < 17 THEN 'Afternoon' ELSE 'Evening' END
      FROM generate_series(0, 23) h ON CONFLICT DO NOTHING;
    INSERT INTO dw.dim_workspace(workspace_id, ws_code, ws_kind, sub_type, capacity, zone_code, zone_type, floor_no, office_code, city)
    SELECT w.workspace_id, w.ws_code, w.ws_kind, COALESCE(d.desk_type, r.room_type), COALESCE(r.capacity, 1),
           z.zone_code, z.zone_type, f.floor_no, o.office_code, o.city
    FROM workspace w JOIN zone z USING (zone_id) JOIN floor f USING (floor_id) JOIN office o USING (office_id)
    LEFT JOIN desk d ON d.workspace_id = w.workspace_id LEFT JOIN room r ON r.workspace_id = w.workspace_id
    ON CONFLICT (workspace_id) DO UPDATE SET ws_code = EXCLUDED.ws_code, sub_type = EXCLUDED.sub_type, capacity = EXCLUDED.capacity,
                                             zone_code = EXCLUDED.zone_code, zone_type = EXCLUDED.zone_type;
    INSERT INTO dw.dim_employee(employee_id, dept_code, work_mode, emp_role)
    SELECT e.employee_id, d.dept_code, e.work_mode, e.emp_role FROM employee e JOIN department d USING (dept_id)
    ON CONFLICT (employee_id) DO UPDATE SET dept_code = EXCLUDED.dept_code, work_mode = EXCLUDED.work_mode;

    TRUNCATE dw.fact_booking;
    INSERT INTO dw.fact_booking
    SELECT b.booking_id, to_char(lower(b.period),'YYYYMMDD')::int, EXTRACT(HOUR FROM lower(b.period)),
           dw_.workspace_key, de.employee_key, b.status,
           ROUND(EXTRACT(EPOCH FROM upper(b.period) - lower(b.period)) / 3600, 2),
           COALESCE(ROUND(EXTRACT(EPOCH FROM b.checked_out_at - b.checked_in_at) / 3600, 2), 0),
           b.attendees, ROUND(100.0 * b.attendees / dw_.capacity, 1),
           lower(b.period)::date - b.created_at::date,
           (b.status = 'NO_SHOW')::int, (b.status = 'CANCELLED')::int, COALESCE(c.late_cancel, FALSE)::int
    FROM booking b JOIN dw.dim_workspace dw_ ON dw_.workspace_id = b.workspace_id
    JOIN dw.dim_employee de ON de.employee_id = b.employee_id
    LEFT JOIN cancellation c ON c.booking_id = b.booking_id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;

    TRUNCATE dw.agg_daily_zone;                                  -- pre-aggregated summary for dashboards
    INSERT INTO dw.agg_daily_zone
    SELECT d.full_date, w.zone_code, count(*), SUM(f.used_hours), count(DISTINCT f.employee_key)
    FROM dw.fact_booking f JOIN dw.dim_date d USING (date_key) JOIN dw.dim_workspace w USING (workspace_key)
    WHERE f.status IN ('COMPLETED','CHECKED_IN') GROUP BY d.full_date, w.zone_code;

    UPDATE dw.etl_run_log SET finished_at = clock_timestamp(), fact_rows = v_rows, status = 'SUCCESS' WHERE run_id = v_run;
END $$;

CALL dw.sp_etl_refresh();
SELECT * FROM dw.etl_run_log ORDER BY run_id DESC LIMIT 1;

\echo '== DW-Q1 Seat-fill of meeting rooms by room type (are big rooms used by small groups?)'
SELECT w.sub_type AS room_type, count(*) AS meetings, ROUND(AVG(f.attendees), 1) AS avg_attendees,
       ROUND(AVG(f.seat_fill_pct), 1) AS avg_seat_fill_pct
FROM dw.fact_booking f JOIN dw.dim_workspace w USING (workspace_key)
WHERE w.ws_kind = 'ROOM' AND f.status = 'COMPLETED' GROUP BY w.sub_type ORDER BY avg_seat_fill_pct;

\echo '== DW-Q2 Office attendance by weekday and department (hybrid-work planning)'
SELECT d.day_name, x.dept_code, ROUND(AVG(x.people), 1) AS avg_people_in_office
FROM (SELECT f.date_key, e.dept_code, count(DISTINCT f.employee_key) AS people
      FROM dw.fact_booking f JOIN dw.dim_workspace w USING (workspace_key) JOIN dw.dim_employee e USING (employee_key)
      WHERE w.ws_kind = 'DESK' AND f.status = 'COMPLETED' GROUP BY f.date_key, e.dept_code) x
JOIN dw.dim_date d USING (date_key)
GROUP BY d.day_name, x.dept_code, EXTRACT(ISODOW FROM d.full_date)
ORDER BY EXTRACT(ISODOW FROM d.full_date), x.dept_code LIMIT 24;

\echo '== DW-Q3 No-show and late-cancellation cost: hours of space wasted per zone type (CUBE)'
SELECT COALESCE(w.zone_type,'ALL') AS zone_type, COALESCE(w.ws_kind,'ALL') AS kind,
       SUM(f.booked_hours) FILTER (WHERE f.is_no_show = 1 OR f.is_late_cancel = 1) AS wasted_hours
FROM dw.fact_booking f JOIN dw.dim_workspace w USING (workspace_key)
GROUP BY CUBE (w.zone_type, w.ws_kind) ORDER BY 1, 2;

\echo '== DW-Q4 Summary table – busiest zone-days'
SELECT * FROM dw.agg_daily_zone ORDER BY people DESC LIMIT 5;

GRANT USAGE ON SCHEMA dw TO p3_management;
GRANT SELECT ON ALL TABLES IN SCHEMA dw TO p3_management;
