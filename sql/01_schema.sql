-- =====================================================================
-- PROJECT 3 : Smart Office Seat & Co-working Space Allocation System
-- File 01    : DDL – schema, keys and integrity constraints   (CO1, CO2)
-- Target     : PostgreSQL 14+ (uses the standard btree_gist extension)
-- =====================================================================
-- Design notes
--  * EER specialisation: WORKSPACE (super-type) -> DESK | ROOM (disjoint,
--    total), mapped with class-table inheritance (sub-type PK = FK to super-type).
--  * Office hierarchy OFFICE 1:N FLOOR 1:N ZONE 1:N WORKSPACE.
--  * Double booking is prevented DECLARATIVELY with an EXCLUSION constraint:
--    no two live bookings of the same workspace may have overlapping
--    tsrange periods. (Project 1 shows the procedural trigger + lock approach.)
-- =====================================================================
SET client_min_messages = warning;
CREATE EXTENSION IF NOT EXISTS btree_gist;          -- lets "=" on integers be used inside a GiST exclusion constraint

DROP TABLE IF EXISTS booking_audit, access_log, cancellation, booking, workspace_amenity, amenity, room, desk,
                     workspace, zone, floor, office, employee, department CASCADE;

CREATE TABLE department (
    dept_id    SERIAL PRIMARY KEY,
    dept_code  VARCHAR(10) NOT NULL UNIQUE,
    dept_name  VARCHAR(60) NOT NULL UNIQUE,
    cost_centre VARCHAR(10) NOT NULL UNIQUE
);
COMMENT ON TABLE department IS 'Business unit (cost centre for space charge-back).';

CREATE TABLE employee (
    employee_id  SERIAL PRIMARY KEY,
    emp_code     VARCHAR(10) NOT NULL UNIQUE,
    full_name    VARCHAR(80) NOT NULL,
    email        VARCHAR(120) NOT NULL UNIQUE CHECK (email LIKE '%@%.%'),
    dept_id      INT NOT NULL REFERENCES department(dept_id),
    manager_id   INT REFERENCES employee(employee_id),            -- recursive relationship (SELF-JOIN queries)
    emp_role     VARCHAR(12) NOT NULL DEFAULT 'EMPLOYEE' CHECK (emp_role IN ('EMPLOYEE','FACILITY_MGR','ADMIN','SECURITY','EXECUTIVE')),
    work_mode    VARCHAR(10) NOT NULL DEFAULT 'HYBRID' CHECK (work_mode IN ('OFFICE','HYBRID','REMOTE')),
    badge_no     VARCHAR(12) NOT NULL UNIQUE,
    is_active    BOOLEAN NOT NULL DEFAULT TRUE,
    CONSTRAINT chk_not_own_manager CHECK (manager_id IS DISTINCT FROM employee_id)
);
COMMENT ON TABLE employee IS 'Employee who books desks/rooms; manager_id gives the reporting hierarchy.';

CREATE TABLE office (
    office_id   SERIAL PRIMARY KEY,
    office_code VARCHAR(10) NOT NULL UNIQUE,
    office_name VARCHAR(80) NOT NULL,
    city        VARCHAR(40) NOT NULL,
    address     VARCHAR(200) NOT NULL,
    opens_at    TIME NOT NULL DEFAULT '07:00',
    closes_at   TIME NOT NULL DEFAULT '22:00',
    CONSTRAINT chk_office_hours CHECK (closes_at > opens_at)
);
COMMENT ON TABLE office IS 'Office building / co-working site with opening hours.';

CREATE TABLE floor (
    floor_id   SERIAL PRIMARY KEY,
    office_id  INT NOT NULL REFERENCES office(office_id) ON DELETE CASCADE,
    floor_no   SMALLINT NOT NULL CHECK (floor_no BETWEEN -2 AND 60),
    floor_name VARCHAR(40),
    UNIQUE (office_id, floor_no)
);
COMMENT ON TABLE floor IS 'Floor of an office (weak entity identified by office + floor_no).';

CREATE TABLE zone (
    zone_id    SERIAL PRIMARY KEY,
    floor_id   INT NOT NULL REFERENCES floor(floor_id) ON DELETE CASCADE,
    zone_code  VARCHAR(12) NOT NULL UNIQUE,
    zone_name  VARCHAR(60) NOT NULL,
    zone_type  VARCHAR(12) NOT NULL CHECK (zone_type IN ('QUIET','COLLAB','TEAM','FOCUS','MEETING','EXECUTIVE')),
    owner_dept INT REFERENCES department(dept_id)                -- NULL = open to all
);
COMMENT ON TABLE zone IS 'Area of a floor (quiet zone, team neighbourhood, meeting block...).';

CREATE TABLE workspace (                                         -- EER super-type
    workspace_id   SERIAL PRIMARY KEY,
    ws_code        VARCHAR(15) NOT NULL UNIQUE,                  -- e.g. DESK-102, RM-ORION
    zone_id        INT NOT NULL REFERENCES zone(zone_id),
    ws_kind        VARCHAR(5) NOT NULL CHECK (ws_kind IN ('DESK','ROOM')),
    status         VARCHAR(12) NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE','MAINTENANCE','RETIRED')),
    UNIQUE (workspace_id, ws_kind)                               -- target of the sub-type FKs below
);
COMMENT ON TABLE workspace IS 'Bookable space – super-type of DESK and ROOM.';

CREATE TABLE desk (                                              -- EER sub-type
    workspace_id  INT PRIMARY KEY,
    ws_kind       VARCHAR(5) NOT NULL DEFAULT 'DESK' CHECK (ws_kind = 'DESK'),
    desk_type     VARCHAR(10) NOT NULL CHECK (desk_type IN ('HOT','FIXED','STANDING','CABIN')),
    assigned_to   INT UNIQUE REFERENCES employee(employee_id),   -- only for FIXED desks / cabins
    monitors      SMALLINT NOT NULL DEFAULT 1 CHECK (monitors BETWEEN 0 AND 3),
    FOREIGN KEY (workspace_id, ws_kind) REFERENCES workspace(workspace_id, ws_kind) ON DELETE CASCADE,
    CONSTRAINT chk_fixed_has_owner CHECK ((desk_type IN ('FIXED','CABIN')) = (assigned_to IS NOT NULL))
);
COMMENT ON TABLE desk IS 'Desk sub-type (the composite FK with ws_kind guarantees disjointness).';

CREATE TABLE room (                                              -- EER sub-type
    workspace_id  INT PRIMARY KEY,
    ws_kind       VARCHAR(5) NOT NULL DEFAULT 'ROOM' CHECK (ws_kind = 'ROOM'),
    room_name     VARCHAR(40) NOT NULL,
    capacity      SMALLINT NOT NULL CHECK (capacity BETWEEN 2 AND 200),
    room_type     VARCHAR(12) NOT NULL CHECK (room_type IN ('HUDDLE','MEETING','BOARDROOM','TRAINING','PHONE_BOOTH')),
    FOREIGN KEY (workspace_id, ws_kind) REFERENCES workspace(workspace_id, ws_kind) ON DELETE CASCADE
);
COMMENT ON TABLE room IS 'Meeting-room sub-type with seating capacity.';

CREATE TABLE amenity (
    amenity_id   SERIAL PRIMARY KEY,
    amenity_code VARCHAR(15) NOT NULL UNIQUE,
    description  VARCHAR(80) NOT NULL
);
COMMENT ON TABLE amenity IS 'Facility such as video-conferencing, whiteboard, docking station.';

CREATE TABLE workspace_amenity (                                 -- M:N  (RESOURCE_AMENITY in the brief)
    workspace_id INT NOT NULL REFERENCES workspace(workspace_id) ON DELETE CASCADE,
    amenity_id   INT NOT NULL REFERENCES amenity(amenity_id),
    quantity     SMALLINT NOT NULL DEFAULT 1 CHECK (quantity >= 1),
    PRIMARY KEY (workspace_id, amenity_id)
);
COMMENT ON TABLE workspace_amenity IS 'Associative entity: amenities available at a workspace.';

CREATE TABLE booking (
    booking_id    SERIAL PRIMARY KEY,
    employee_id   INT NOT NULL REFERENCES employee(employee_id),
    workspace_id  INT NOT NULL REFERENCES workspace(workspace_id),
    period        TSRANGE NOT NULL,                              -- half-open [start, end)
    attendees     SMALLINT NOT NULL DEFAULT 1 CHECK (attendees >= 1),
    title         VARCHAR(100),
    status        VARCHAR(10) NOT NULL DEFAULT 'CONFIRMED'
                  CHECK (status IN ('CONFIRMED','CHECKED_IN','COMPLETED','CANCELLED','NO_SHOW')),
    created_at    TIMESTAMP NOT NULL DEFAULT now(),
    checked_in_at  TIMESTAMP,
    checked_out_at TIMESTAMP,
    CONSTRAINT chk_period_valid   CHECK (NOT isempty(period) AND lower_inc(period) AND NOT upper_inc(period)),
    CONSTRAINT chk_period_sameday CHECK (upper(period) - lower(period) <= INTERVAL '10 hours'
                                         AND lower(period)::date = (upper(period) - INTERVAL '1 microsecond')::date),
    CONSTRAINT chk_checkout_after CHECK (checked_out_at IS NULL OR checked_out_at > checked_in_at),
    -- *** the core rule: no overlapping live bookings for the same workspace ***
    CONSTRAINT ex_no_double_booking EXCLUDE USING gist (workspace_id WITH =, period WITH &&)
        WHERE (status IN ('CONFIRMED','CHECKED_IN','COMPLETED'))
);
COMMENT ON TABLE booking IS 'Reservation of one workspace for a time range; overlap prevented by exclusion constraint.';
COMMENT ON COLUMN booking.period IS 'tsrange [start, end) – 10:00-12:00 and 12:00-14:00 do not overlap';

CREATE TABLE cancellation (
    cancellation_id SERIAL PRIMARY KEY,
    booking_id      INT NOT NULL UNIQUE REFERENCES booking(booking_id) ON DELETE CASCADE,
    cancelled_by    INT NOT NULL REFERENCES employee(employee_id),
    cancelled_at    TIMESTAMP NOT NULL DEFAULT now(),
    reason          VARCHAR(150) NOT NULL,
    late_cancel     BOOLEAN NOT NULL DEFAULT FALSE               -- < 1 h before start
);
COMMENT ON TABLE cancellation IS 'Cancellation history.';

CREATE TABLE access_log (
    log_id      BIGSERIAL PRIMARY KEY,
    employee_id INT NOT NULL REFERENCES employee(employee_id),
    office_id   INT NOT NULL REFERENCES office(office_id),
    gate        VARCHAR(20) NOT NULL,
    direction   CHAR(3) NOT NULL CHECK (direction IN ('IN','OUT')),
    event_ts    TIMESTAMP NOT NULL,
    granted     BOOLEAN NOT NULL DEFAULT TRUE
);
COMMENT ON TABLE access_log IS 'Badge-reader events at office gates (actual presence).';

CREATE TABLE booking_audit (
    audit_id    BIGSERIAL PRIMARY KEY,
    booking_id  INT NOT NULL,
    action      VARCHAR(10) NOT NULL,
    old_status  VARCHAR(10),
    new_status  VARCHAR(10),
    old_period  TSRANGE,
    new_period  TSRANGE,
    changed_by  TEXT NOT NULL DEFAULT current_user,
    changed_at  TIMESTAMP NOT NULL DEFAULT clock_timestamp()
);
COMMENT ON TABLE booking_audit IS 'Trigger-maintained audit of bookings.';
