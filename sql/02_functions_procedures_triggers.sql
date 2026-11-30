-- =====================================================================
-- PROJECT 3 : Smart Office Seat & Co-working Space Allocation System
-- File 02    : Functions, procedures (incl. cursor) and triggers   (CO3)
-- =====================================================================
-- Business rules
--  BR1  No two live bookings of one workspace overlap.   ex_no_double_booking (declarative)
--  BR2  An employee can hold only ONE desk at any moment (rooms are extra).
--       Enforced in trg_booking_validate under an advisory lock on the employee.
--  BR3  Room attendees <= capacity; bookings inside office opening hours.
--  BR4  Only ACTIVE workspaces can be booked; FIXED desks/cabins only by their
--       assignee; TEAM-zone desks only by the owning department.
--  BR5  Check-in allowed from 15 min before start until 30 min after start;
--       later => the booking is released as NO_SHOW.      sp_release_no_shows (cursor)
--  BR6  Cancelling < 1 h before start is flagged late_cancel.  trg_cancellation_apply
--  BR7  Putting a workspace into MAINTENANCE cancels its future bookings.
--  BR8  Every booking change is audited.                trg_booking_audit
-- =====================================================================

-- ------------------------------------------------------------------ FUNCTION 1
CREATE OR REPLACE FUNCTION fn_workspace_available(p_ws INT, p_start TIMESTAMP, p_end TIMESTAMP)
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
    SELECT EXISTS (SELECT 1 FROM workspace WHERE workspace_id = p_ws AND status = 'ACTIVE')
       AND NOT EXISTS (SELECT 1 FROM booking b WHERE b.workspace_id = p_ws
                         AND b.status IN ('CONFIRMED','CHECKED_IN','COMPLETED')
                         AND b.period && tsrange(p_start, p_end));
$$;

-- ------------------------------------------------------------------ FUNCTION 2 : utilisation %
CREATE OR REPLACE FUNCTION fn_utilization_pct(p_ws INT, p_from DATE, p_to DATE)
RETURNS NUMERIC LANGUAGE plpgsql STABLE AS $$
DECLARE v_open NUMERIC; v_used NUMERIC;
BEGIN
    SELECT EXTRACT(EPOCH FROM (o.closes_at - o.opens_at)) / 3600
           * (SELECT count(*) FROM generate_series(p_from, p_to, INTERVAL '1 day') d WHERE EXTRACT(ISODOW FROM d) < 6)
      INTO v_open
      FROM workspace w JOIN zone z USING (zone_id) JOIN floor f USING (floor_id) JOIN office o USING (office_id)
     WHERE w.workspace_id = p_ws;
    SELECT COALESCE(SUM(EXTRACT(EPOCH FROM upper(b.period * r) - lower(b.period * r)) / 3600), 0)
      INTO v_used
      FROM booking b, tsrange(p_from::timestamp, (p_to + 1)::timestamp) r
     WHERE b.workspace_id = p_ws AND b.status IN ('CHECKED_IN','COMPLETED') AND b.period && r;
    RETURN CASE WHEN v_open > 0 THEN ROUND(100 * v_used / v_open, 2) ELSE 0 END;
END $$;

-- ------------------------------------------------------------------ FUNCTION 3 : find a free hot desk in a zone
CREATE OR REPLACE FUNCTION fn_free_desks(p_zone_code TEXT, p_start TIMESTAMP, p_end TIMESTAMP)
RETURNS TABLE (workspace_id INT, ws_code VARCHAR, monitors SMALLINT)
LANGUAGE sql STABLE AS $$
    SELECT w.workspace_id, w.ws_code, d.monitors
    FROM workspace w JOIN desk d USING (workspace_id) JOIN zone z USING (zone_id)
    WHERE z.zone_code = p_zone_code AND w.status = 'ACTIVE' AND d.desk_type IN ('HOT','STANDING')
      AND fn_workspace_available(w.workspace_id, p_start, p_end)
    ORDER BY d.monitors DESC, w.ws_code;
$$;

-- ================================================================== TRIGGERS
-- ------------------------------------------------------------------ TRIGGER 1 : validation (BR2-BR4)
CREATE OR REPLACE FUNCTION trg_fn_booking_validate() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_ws workspace%ROWTYPE; v_cap SMALLINT; v_open TIME; v_close TIME;
    v_desk desk%ROWTYPE; v_zone_dept INT; v_emp employee%ROWTYPE;
BEGIN
    IF NEW.status NOT IN ('CONFIRMED','CHECKED_IN') THEN RETURN NEW; END IF;          -- history rows are not re-validated
    IF TG_OP = 'UPDATE' AND NEW.period = OLD.period AND NEW.workspace_id = OLD.workspace_id
       AND NEW.attendees = OLD.attendees AND OLD.status IN ('CONFIRMED','CHECKED_IN') THEN
        RETURN NEW;                                                                      -- status-only change
    END IF;
    SELECT * INTO v_ws FROM workspace WHERE workspace_id = NEW.workspace_id;
    SELECT * INTO v_emp FROM employee WHERE employee_id = NEW.employee_id;
    IF NOT v_emp.is_active THEN RAISE EXCEPTION 'Employee % is inactive', v_emp.emp_code; END IF;
    IF v_ws.status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Workspace % is % and cannot be booked', v_ws.ws_code, v_ws.status;
    END IF;
    SELECT o.opens_at, o.closes_at, z.owner_dept INTO v_open, v_close, v_zone_dept
      FROM zone z JOIN floor f USING (floor_id) JOIN office o USING (office_id) WHERE z.zone_id = v_ws.zone_id;
    IF lower(NEW.period)::time < v_open OR (upper(NEW.period) - INTERVAL '1 microsecond')::time >= v_close THEN
        RAISE EXCEPTION 'Booking % must lie within office hours % - %', NEW.period, v_open, v_close;
    END IF;

    IF v_ws.ws_kind = 'ROOM' THEN
        SELECT capacity INTO v_cap FROM room WHERE workspace_id = NEW.workspace_id;
        IF NEW.attendees > v_cap THEN
            RAISE EXCEPTION 'Room % holds % people, % requested', v_ws.ws_code, v_cap, NEW.attendees;
        END IF;
        IF upper(NEW.period) - lower(NEW.period) > INTERVAL '4 hours' THEN
            RAISE EXCEPTION 'Meeting rooms can be booked for at most 4 hours';
        END IF;
    ELSE
        SELECT * INTO v_desk FROM desk WHERE workspace_id = NEW.workspace_id;
        IF v_desk.desk_type IN ('FIXED','CABIN') AND v_desk.assigned_to <> NEW.employee_id THEN
            RAISE EXCEPTION 'Desk % is assigned to another employee', v_ws.ws_code;
        END IF;
        IF v_zone_dept IS NOT NULL AND v_zone_dept <> v_emp.dept_id THEN
            RAISE EXCEPTION 'Desk % is in a team zone reserved for another department', v_ws.ws_code;
        END IF;
        IF NEW.attendees <> 1 THEN RAISE EXCEPTION 'A desk booking is for exactly one person'; END IF;
        -- BR2: serialise all desk bookings of THIS employee (two concurrent requests for different desks)
        PERFORM pg_advisory_xact_lock(3, NEW.employee_id);
        IF EXISTS (SELECT 1 FROM booking b JOIN workspace w USING (workspace_id)
                    WHERE b.employee_id = NEW.employee_id AND w.ws_kind = 'DESK' AND b.booking_id <> NEW.booking_id
                      AND b.status IN ('CONFIRMED','CHECKED_IN') AND b.period && NEW.period) THEN
            RAISE EXCEPTION 'EMPLOYEE_ALREADY_HAS_DESK: % already holds a desk during %', v_emp.emp_code, NEW.period;
        END IF;
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER trg_booking_validate BEFORE INSERT OR UPDATE ON booking
FOR EACH ROW EXECUTE FUNCTION trg_fn_booking_validate();

-- ------------------------------------------------------------------ TRIGGER 2 : audit (BR8)
CREATE OR REPLACE FUNCTION trg_fn_booking_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO booking_audit(booking_id, action, new_status, new_period) VALUES (NEW.booking_id, 'INSERT', NEW.status, NEW.period);
    ELSIF NEW.status IS DISTINCT FROM OLD.status OR NEW.period IS DISTINCT FROM OLD.period THEN
        INSERT INTO booking_audit(booking_id, action, old_status, new_status, old_period, new_period)
        VALUES (NEW.booking_id, 'UPDATE', OLD.status, NEW.status, OLD.period, NEW.period);
    END IF;
    RETURN NULL;
END $$;
CREATE TRIGGER trg_booking_audit AFTER INSERT OR UPDATE ON booking
FOR EACH ROW EXECUTE FUNCTION trg_fn_booking_audit();

-- ------------------------------------------------------------------ TRIGGER 3 : cancellation (BR6)
CREATE OR REPLACE FUNCTION trg_fn_cancellation_apply() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_b booking%ROWTYPE;
BEGIN
    SELECT * INTO v_b FROM booking WHERE booking_id = NEW.booking_id FOR UPDATE;
    IF v_b.status <> 'CONFIRMED' THEN
        RAISE EXCEPTION 'Only CONFIRMED bookings can be cancelled (booking % is %)', NEW.booking_id, v_b.status;
    END IF;
    IF NEW.cancelled_at >= lower(v_b.period) THEN
        RAISE EXCEPTION 'Booking % has already started – it cannot be cancelled', NEW.booking_id;
    END IF;
    NEW.late_cancel := lower(v_b.period) - NEW.cancelled_at < INTERVAL '1 hour';
    UPDATE booking SET status = 'CANCELLED' WHERE booking_id = NEW.booking_id;
    RETURN NEW;
END $$;
CREATE TRIGGER trg_cancellation_apply BEFORE INSERT ON cancellation
FOR EACH ROW EXECUTE FUNCTION trg_fn_cancellation_apply();

-- ------------------------------------------------------------------ TRIGGER 4 : maintenance (BR7)
CREATE OR REPLACE FUNCTION trg_fn_workspace_maintenance() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.status IN ('MAINTENANCE','RETIRED') AND OLD.status = 'ACTIVE' THEN
        INSERT INTO cancellation(booking_id, cancelled_by, cancelled_at, reason)
        SELECT b.booking_id, b.employee_id, now(), 'Workspace ' || NEW.ws_code || ' moved to ' || NEW.status
          FROM booking b WHERE b.workspace_id = NEW.workspace_id AND b.status = 'CONFIRMED' AND lower(b.period) > now();
    END IF;
    RETURN NULL;
END $$;
CREATE TRIGGER trg_workspace_maintenance AFTER UPDATE OF status ON workspace
FOR EACH ROW EXECUTE FUNCTION trg_fn_workspace_maintenance();

-- ================================================================== PROCEDURES
-- ------------------------------------------------------------------ PROCEDURE 1 : book a named workspace
CREATE OR REPLACE PROCEDURE sp_book_workspace(p_emp_code TEXT, p_ws_code TEXT, p_start TIMESTAMP, p_end TIMESTAMP,
                                              p_attendees INT DEFAULT 1, p_title TEXT DEFAULT NULL,
                                              INOUT p_booking_id INT DEFAULT NULL)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_emp INT; v_ws INT;
BEGIN
    SELECT employee_id INTO v_emp FROM employee WHERE emp_code = p_emp_code;
    SELECT workspace_id INTO v_ws FROM workspace WHERE ws_code = p_ws_code;
    IF v_emp IS NULL OR v_ws IS NULL THEN RAISE EXCEPTION 'Unknown employee % or workspace %', p_emp_code, p_ws_code; END IF;
    IF p_start < now() - INTERVAL '5 minutes' THEN RAISE EXCEPTION 'Cannot book in the past'; END IF;
    BEGIN
        INSERT INTO booking(employee_id, workspace_id, period, attendees, title)
        VALUES (v_emp, v_ws, tsrange(p_start, p_end, '[)'), p_attendees, p_title)
        RETURNING booking_id INTO p_booking_id;
    EXCEPTION WHEN exclusion_violation THEN
        RAISE EXCEPTION 'BOOKING_CONFLICT: % is already booked for an overlapping period of [%, %)', p_ws_code, p_start, p_end
              USING ERRCODE = 'exclusion_violation';
    END;
END $$;

-- ------------------------------------------------------------------ PROCEDURE 2 : dynamic auto-allocation of a hot desk
-- Tries the best free desk; if another session grabs it first (exclusion
-- violation), it simply moves on to the next candidate -> race-safe.
CREATE OR REPLACE PROCEDURE sp_auto_allocate_desk(p_emp_code TEXT, p_zone_code TEXT, p_start TIMESTAMP, p_end TIMESTAMP,
                                                  INOUT p_ws_code TEXT DEFAULT NULL, INOUT p_booking_id INT DEFAULT NULL)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_cand RECORD;
BEGIN
    FOR v_cand IN SELECT * FROM fn_free_desks(p_zone_code, p_start, p_end) LOOP
        BEGIN
            CALL sp_book_workspace(p_emp_code, v_cand.ws_code, p_start, p_end, 1, 'Auto-allocated', p_booking_id);
            p_ws_code := v_cand.ws_code;
            RETURN;
        EXCEPTION WHEN exclusion_violation THEN
            RAISE NOTICE 'desk % taken concurrently – trying next', v_cand.ws_code;
        END;
    END LOOP;
    RAISE EXCEPTION 'NO_DESK_AVAILABLE in zone % for [%, %)', p_zone_code, p_start, p_end;
END $$;

-- ------------------------------------------------------------------ PROCEDURE 3 : cancel
CREATE OR REPLACE PROCEDURE sp_cancel_booking(p_booking_id INT, p_emp_code TEXT, p_reason TEXT)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_emp employee%ROWTYPE; v_owner INT;
BEGIN
    SELECT * INTO v_emp FROM employee WHERE emp_code = p_emp_code;
    SELECT employee_id INTO v_owner FROM booking WHERE booking_id = p_booking_id;
    IF v_owner IS NULL THEN RAISE EXCEPTION 'Booking % not found', p_booking_id; END IF;
    IF v_owner <> v_emp.employee_id AND v_emp.emp_role NOT IN ('FACILITY_MGR','ADMIN') THEN
        RAISE EXCEPTION 'Only the owner or a facility manager can cancel booking %', p_booking_id;
    END IF;
    INSERT INTO cancellation(booking_id, cancelled_by, reason) VALUES (p_booking_id, v_emp.employee_id, p_reason);  -- trigger does the rest
END $$;

-- ------------------------------------------------------------------ PROCEDURE 4 : check-in / check-out (BR5)
CREATE OR REPLACE PROCEDURE sp_check_in(p_booking_id INT, p_at TIMESTAMP DEFAULT now()::timestamp)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_b booking%ROWTYPE;
BEGIN
    SELECT * INTO v_b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF v_b.status <> 'CONFIRMED' THEN RAISE EXCEPTION 'Booking % is % – cannot check in', p_booking_id, v_b.status; END IF;
    IF p_at < lower(v_b.period) - INTERVAL '15 minutes' OR p_at > lower(v_b.period) + INTERVAL '30 minutes' THEN
        RAISE EXCEPTION 'Check-in window is 15 min before to 30 min after %', lower(v_b.period);
    END IF;
    UPDATE booking SET status = 'CHECKED_IN', checked_in_at = p_at WHERE booking_id = p_booking_id;
END $$;

CREATE OR REPLACE PROCEDURE sp_check_out(p_booking_id INT, p_at TIMESTAMP DEFAULT now()::timestamp)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
    UPDATE booking SET status = 'COMPLETED', checked_out_at = p_at,
                       period = tsrange(lower(period), GREATEST(LEAST(upper(period), p_at), lower(period) + INTERVAL '1 minute'), '[)')   -- early leave frees the slot
     WHERE booking_id = p_booking_id AND status = 'CHECKED_IN';
    IF NOT FOUND THEN RAISE EXCEPTION 'Booking % is not checked in', p_booking_id; END IF;
END $$;

-- ------------------------------------------------------------------ PROCEDURE 5 : release no-shows with an explicit CURSOR (BR5)
CREATE OR REPLACE PROCEDURE sp_release_no_shows(p_as_of TIMESTAMP DEFAULT now()::timestamp, INOUT p_released INT DEFAULT 0)
LANGUAGE plpgsql AS $$
DECLARE
    c_late CURSOR FOR SELECT booking_id FROM booking
                       WHERE status = 'CONFIRMED' AND lower(period) + INTERVAL '30 minutes' < p_as_of
                       FOR UPDATE SKIP LOCKED;          -- never wait for rows another session is checking in
    v_id INT;
BEGIN
    p_released := 0;
    OPEN c_late;
    LOOP
        FETCH c_late INTO v_id;
        EXIT WHEN NOT FOUND;
        UPDATE booking SET status = 'NO_SHOW' WHERE CURRENT OF c_late;
        p_released := p_released + 1;
    END LOOP;
    CLOSE c_late;
END $$;
