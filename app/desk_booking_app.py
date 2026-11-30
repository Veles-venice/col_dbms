#!/usr/bin/env python3
"""
PROJECT 3 – Smart Office Seat & Co-working Space Allocation System
Integration demo: SQL injection vs parameterised queries, and a REAL two-thread
race for the same desk (two connections, exactly like two employees clicking
"Book" at the same moment).

    pip install psycopg2-binary
    export PGHOST=localhost PGUSER=postgres PGPASSWORD=... PGDATABASE=p3_smart_office
    python app/desk_booking_app.py
"""
import os, threading, time, datetime as dt
import psycopg2

DB = os.environ.get("PGDATABASE", "p3_smart_office")
PAYLOAD = "x' UNION SELECT emp_code, email FROM employee --"


def find_rooms_UNSAFE(cur, amenity):
    cur.execute("SELECT w.ws_code, r.room_name FROM room r JOIN workspace w USING (workspace_id) "
                "JOIN workspace_amenity USING (workspace_id) JOIN amenity a USING (amenity_id) "
                "WHERE a.amenity_code = '" + amenity + "'")                       # vulnerable
    return cur.fetchall()


def find_rooms(cur, amenity):
    cur.execute("SELECT w.ws_code, r.room_name FROM room r JOIN workspace w USING (workspace_id) "
                "JOIN workspace_amenity USING (workspace_id) JOIN amenity a USING (amenity_id) "
                "WHERE a.amenity_code = %s", (amenity,))                          # parameterised
    return cur.fetchall()


def try_book(emp, desk, start, end, delay, results, hold):
    con = psycopg2.connect(dbname=DB)
    cur = con.cursor()
    time.sleep(delay)
    t0 = time.time()
    try:
        cur.execute("CALL sp_book_workspace(%s, %s, %s, %s, 1, 'APP-RACE', NULL)", (emp, desk, start, end))
        time.sleep(hold)                                   # keep the transaction open for a moment
        con.commit()
        results[emp] = f"BOOKED after {time.time() - t0:.1f}s"
    except psycopg2.Error as e:
        con.rollback()
        results[emp] = f"REJECTED after {time.time() - t0:.1f}s: {e.diag.message_primary[:70]}"
    con.close()


def main():
    con = psycopg2.connect(dbname=DB); cur = con.cursor()
    print("== Rooms with VC:", len(find_rooms(cur, "VC")))
    print("== Payload", repr(PAYLOAD))
    print("   UNSAFE ->", find_rooms_UNSAFE(cur, PAYLOAD)[:3], "... (employee e-mails leaked)")
    print("   SAFE   ->", find_rooms(cur, PAYLOAD))
    con.rollback()

    day = dt.date.today() + dt.timedelta(days=25)
    cur.execute("DELETE FROM booking_audit WHERE booking_id IN (SELECT booking_id FROM booking WHERE title = 'APP-RACE')")
    cur.execute("DELETE FROM booking WHERE title = 'APP-RACE'"); con.commit()
    cur.execute("SELECT emp_code FROM employee WHERE is_active AND emp_role = 'EMPLOYEE' AND dept_id = 5 ORDER BY 1 LIMIT 2")
    a, b = [r[0] for r in cur.fetchall()]
    res = {}
    ta = threading.Thread(target=try_book, args=(a, "DESK-102", dt.datetime.combine(day, dt.time(10)), dt.datetime.combine(day, dt.time(12)), 0.0, res, 2.0))
    tb = threading.Thread(target=try_book, args=(b, "DESK-102", dt.datetime.combine(day, dt.time(11)), dt.datetime.combine(day, dt.time(13)), 0.3, res, 0.0))
    ta.start(); tb.start(); ta.join(); tb.join()
    print("== Race for DESK-102 (A 10-12, B 11-13):")
    for k, v in res.items():
        print("  ", k, v)
    con.close()


if __name__ == "__main__":
    main()
