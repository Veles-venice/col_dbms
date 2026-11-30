# 1. Introduction

Hybrid offices replace assigned seats with hot desks, meeting rooms, focus pods and cabins that are shared by time slot. Without a central database the same desk is promised twice, meeting rooms sit empty while people search for space, and facility managers cannot tell which floors are over- or under-used.

The **Smart Office Seat & Co-working Space Allocation System** is a PostgreSQL database for flexible workspace allocation across two offices (Bengaluru HQ and a Pune co-working hub). It stores bookings as PostgreSQL *range* values and prevents double booking *declaratively* with an **exclusion constraint**, so no application code can bypass the rule. It also records check-in/out, cancellations, badge-reader access and occupancy analytics.

# 2. Objectives and Scope

| # | Objective | Implementation |
|---|---|---|
| O1 | Desk and room reservation | `sp_book_workspace`, `sp_auto_allocate_desk` |
| O2 | Prevent overlapping reservations | `EXCLUDE USING gist (workspace_id WITH =, period WITH &&)` |
| O3 | Track check-in / check-out | `sp_check_in`, `sp_check_out`, no-show cursor job |
| O4 | Room capacity and amenities | ROOM.capacity, AMENITY, WORKSPACE_AMENITY (M:N), `v_room_finder` |
| O5 | Measure utilisation | `fn_utilization_pct`, zone ranking, star schema |
| O6 | Cancellation and access history | CANCELLATION, ACCESS_LOG, BOOKING_AUDIT |

**In scope:** desks (hot, fixed, standing, cabins), meeting rooms, two offices, booking life-cycle, team zones, badge events. **Out of scope:** visitor management, parking, catering orders.

# 3. Stakeholders and Users

| Stakeholder | DB role | Capabilities |
|---|---|---|
| Employee | `p3_employee` | Browse space, book/cancel/check in via procedures, see own bookings only (RLS) |
| Facility manager | `p3_facility_mgr` | Manage offices/floors/zones/workspaces/amenities, view all bookings, run the no-show job |
| Office administrator | `p3_admin` | Full DML except editing the audit/access logs |
| Security staff | `p3_security` | Insert/read badge events; read who is booked where but **not** meeting titles (column privilege) |
| Management | `p3_management` | Utilisation views, functions and data warehouse |

# 4. Requirements

**Functional.** FR1 maintain the office → floor → zone → workspace hierarchy · FR2 desk/room sub-types and amenities · FR3 book a specific workspace or let the system allocate the best free hot desk · FR4 reject overlapping bookings · FR5 enforce room capacity, office hours, fixed-desk ownership and team zones · FR6 check-in window and automatic no-show release · FR7 cancellation with late-cancel flag · FR8 maintenance cancels future bookings · FR9 badge access log · FR10 utilisation and occupancy reports.

**Non-functional.** NFR1 correct under concurrent booking (no double allocation, no deadlock left unhandled) · NFR2 privacy – employees see only their own bookings, security cannot read meeting titles · NFR3 overlap search uses a GiST index · NFR4 full audit.

# 5. Business Rules

| ID | Rule | Enforced by |
|---|---|---|
| BR1 | No two live (CONFIRMED / CHECKED_IN / COMPLETED) bookings of the same workspace may overlap. Ranges are half-open `[start, end)` | Exclusion constraint `ex_no_double_booking` |
| BR2 | An employee may hold only one desk at a time (rooms are additional) | `trg_booking_validate` under `pg_advisory_xact_lock(3, employee_id)` |
| BR3 | Room attendees ≤ capacity; rooms ≤ 4 h; desks for one person; same-day bookings ≤ 10 h within office hours | Trigger + CHECK constraints |
| BR4 | Only ACTIVE workspaces; FIXED desks/cabins only by their assignee; TEAM-zone desks only by the owning department | Trigger |
| BR5 | Check-in from 15 min before to 30 min after start; later ⇒ NO_SHOW (slot is freed) | `sp_check_in`, `sp_release_no_shows` (cursor) |
| BR6 | Cancellation only before start; < 1 h before ⇒ `late_cancel` | `trg_cancellation_apply` |
| BR7 | A workspace moved to MAINTENANCE/RETIRED cancels its future bookings | `trg_workspace_maintenance` |
| BR8 | Every booking insert/status/period change is audited | `trg_booking_audit` |
| BR9 | Early check-out shortens the booked period so the remaining time becomes bookable | `sp_check_out` |

# 6. Conceptual Design (ER / EER)

| Relationship | Cardinality | Participation |
|---|---|---|
| OFFICE *has* FLOOR | 1 : N | Floor total (weak entity, key = office + floor_no) |
| FLOOR *contains* ZONE | 1 : N | Zone total |
| ZONE *contains* WORKSPACE | 1 : N | Workspace total |
| DEPARTMENT *owns* ZONE (team zones) | 1 : N | Zone partial |
| WORKSPACE *is a* DESK / ROOM | ISA – disjoint, total | — |
| WORKSPACE *offers* AMENITY | **M : N** via WORKSPACE_AMENITY | Both partial |
| EMPLOYEE *belongs to* DEPARTMENT | N : 1 | Employee total |
| EMPLOYEE *manages* EMPLOYEE | 1 : N (recursive) | Partial |
| EMPLOYEE *is assigned* DESK (fixed) | 1 : 0..1 | Partial |
| EMPLOYEE *makes* BOOKING *for* WORKSPACE | 1 : N each | Booking total on both |
| BOOKING *has* CANCELLATION | 1 : 0..1 | Cancellation total |
| EMPLOYEE *generates* ACCESS_LOG at OFFICE | 1 : N | Log total |

**EER specialisation.** WORKSPACE is a super-type with two **disjoint, total** sub-types, DESK and ROOM, mapped with *class-table inheritance*. Each sub-type's primary key is also a foreign key to WORKSPACE. Disjointness is enforced declaratively: the sub-type tables carry `ws_kind` fixed by a CHECK (`'DESK'` or `'ROOM'`), and the FK is composite `(workspace_id, ws_kind) → workspace(workspace_id, ws_kind)`, so a ROOM workspace can never get a DESK row (test TC-19). The **recursive relationship** *manages* on EMPLOYEE supports SELF-JOIN and recursive-CTE queries. FLOOR is a **weak entity** identified by `(office_id, floor_no)`.

![ER diagram – Smart Office Seat & Co-working Allocation](er_diagram.png){width=6.5in}

# 7. Relational Schema and Data Dictionary

{{DATA_DICTIONARY}}

# 8. Functional Dependencies and Normalisation

**Starting relation (spreadsheet used by the facility team):**
`SEAT_SHEET(date, slot_start, slot_end, ws_code, ws_kind, desk_type, room_capacity, zone_code, zone_type, floor_no, office_code, city, emp_code, emp_name, dept_code, dept_name, manager_code, {amenity_code, amenity_desc}, status, checked_in, cancel_reason)`

**FDs:** FD1 `ws_code → ws_kind, zone_code, status`; FD2 `ws_code → desk_type, monitors` (desks) / `ws_code → capacity, room_type` (rooms); FD3 `zone_code → zone_type, floor_id, owner_dept`; FD4 `floor_id → office_code, floor_no` and `{office_code, floor_no} → floor_id`; FD5 `office_code → city, address, opening hours`; FD6 `emp_code → emp_name, dept_code, manager_code, badge_no`; FD7 `dept_code → dept_name, cost_centre`; FD8 `amenity_code → amenity_desc`; FD9 `{ws_code, period} → emp_code, status, attendees, title` (no overlap ⇒ a workspace + period identifies the booking); FD10 `booking_id → cancel_reason, cancelled_at`.

| Step | Problem | Result |
|---|---|---|
| 1NF | Repeating amenity group; check-in stored as "Y/N + time" text | AMENITY + WORKSPACE_AMENITY(ws, amenity); timestamps as columns |
| 2NF | Key `{ws_code, date, slot_start}`: FD1–FD3 depend only on `ws_code` (partial) | WORKSPACE separated from BOOKING |
| 3NF | Transitive chains: `ws_code → zone_code → floor → office → city`; `emp_code → dept_code → dept_name` | ZONE, FLOOR, OFFICE, DEPARTMENT, EMPLOYEE |
| 3NF | Desk-only and room-only attributes create NULL-heavy rows | DESK and ROOM sub-type tables |
| BCNF | FLOOR has two candidate keys (`floor_id`, `{office_id, floor_no}`); both determine everything ⇒ BCNF. BOOKING's determinants (`booking_id`; `{workspace_id, period}` for live rows) are keys | All relations in BCNF |

**Note on `{workspace_id, period}`.** It is a candidate key only for *live* bookings, because cancelled rows may repeat a period. A plain UNIQUE constraint cannot express this, which is why the rule is implemented as a **partial exclusion constraint** (`WHERE status IN (…)`) with the `&&` (overlap) operator instead of `=`.

# 9. SQL Implementation and Query Catalogue

| File | Contents |
|---|---|
| `01_schema.sql` | 14 tables, `tsrange`, exclusion constraint, EER sub-types with composite FKs |
| `02_functions_procedures_triggers.sql` | 3 functions, 6 procedures (cursor in `sp_release_no_shows`), 4 triggers |
| `03_seed_data.sql` | 8 weeks history + 2 weeks ahead, ~3 100 bookings, ~3 200 badge events |
| `04_views_indexes.sql` | 5 views, 7 indexes (expression, partial), GiST plan |
| `05_queries.sql` | 19 query groups |
| `06_transactions.sql` | 9 scenarios incl. the Desk 102 challenge |
| `07_concurrency_session_A/B.sql` | 4-part two-session demo |
| `08_security_rbac.sql` | RBAC, RLS, column privileges, UNION-based injection demo |
| `09_star_schema_etl.sql` | Star schema + summary table + ETL |
| `10_test_cases.sql` | 32 tests |

| Query | Brief requirement | Technique |
|---|---|---|
| Q1 | Rooms with capacity ≥ 20 available in an interval | NOT EXISTS + range overlap `&&` |
| Q2 | Peak booking hours | generate_series, CROSS JOIN LATERAL, RANK |
| Q3 | Rank zones by utilisation | RANK, DENSE_RANK PARTITION BY |
| Q4 | Reservations without check-in | FILTER + correlated NOT EXISTS on badge log |
| Q5 | Resources below average utilisation | CTE + correlated AVG |
| Q6, Q7 | Daily / weekly occupancy (CTE) | Moving average window, LAG |
| Q8 | Reporting hierarchy | Recursive CTE |
| Q9 | Manager + team co-location | SELF JOIN on EMPLOYEE |
| Q10 | Both offices / room-only bookers | INTERSECT, EXCEPT, UNION ALL |
| Q11 | Badge vs booking anomalies | FULL OUTER JOIN |
| Q12 | Amenity coverage | CROSS JOIN + LEFT JOIN |
| Q13 | Above-department-average bookers | Correlated subquery |
| Q14 | Room turnover gaps | LAG over partition |
| Q15–Q17 | Sub-totals | ROLLUP, FILTER, GROUPING SETS |
| Q18 | Current availability view, free-desk function | Views, set-returning function |
| Q19 | Index justification | GiST vs sequential scan on 200 000 ranges |

# 10. Views and Indexes

| View | Purpose |
|---|---|
| `v_current_availability` | Required: FREE / RESERVED / OCCUPIED / MAINTENANCE per workspace, current user, next booking |
| `v_room_finder` | Room + capacity + amenity list in one row |
| `v_no_shows` | Reservations never checked in |
| `v_zone_utilization_30d` | Average utilisation per zone |
| `v_today_schedule` | Public schedule without personal data |

| Index | Why |
|---|---|
| GiST from `ex_no_double_booking` | Enforces BR1 and answers every `period &&` availability query |
| `idx_booking_emp_start (employee_id, lower(period))` | Expression index for "my bookings" and the BR2 check |
| `idx_booking_confirmed_start` (partial) | No-show job scans only CONFIRMED rows |
| `idx_booking_start_day` | Occupancy per day |
| `idx_access_emp_ts` | Presence and anomaly reports |
| `idx_ws_amenity_amenity` | Reverse lookup "workspaces with VC" on the M:N table |
| `idx_workspace_zone`, `idx_employee_manager` | FK / recursive joins |

**Measured effect (Q19, 200 000 bookings):** {{PERF}}.

# 11. Procedures, Functions, Cursor and Triggers

{{OBJECT_SUMMARY}}

**Dynamic allocation (`sp_auto_allocate_desk`).** The procedure lists free hot desks ordered by monitor count and tries to book each one inside its own exception block. If another session takes the same desk first, the insert waits for that transaction and then raises `exclusion_violation`. The procedure catches the error, logs *"taken concurrently – trying next"*, and moves to the next desk. The result is race-safe allocation without table locks.

**Cursor (`sp_release_no_shows`).** The cursor is declared with `FOR UPDATE SKIP LOCKED`. It walks overdue CONFIRMED bookings and marks each one NO_SHOW with `UPDATE … WHERE CURRENT OF`. Rows that another session is checking in at that moment are skipped instead of waited for.

# 12. Transactions

| Scenario | Demonstrates | Result |
|---|---|---|
| T1 | **Mandatory:** Desk 102 for A 10:00–12:00 – COMMIT | Booked |
| T2 | B asks 11:00–13:00 – exclusion violation – ROLLBACK | Rejected |
| T3 | B takes 12:00–14:00 (adjacent) – COMMIT | Booked |
| T4 | **SAVEPOINT**: desk booked, room step fails on capacity, `ROLLBACK TO SAVEPOINT`, bigger room booked, COMMIT | Desk + correct room |
| T5 | BR2: second simultaneous desk for C – ROLLBACK | Rejected |
| T6 | Check-in, early check-out (period shrinks), another employee books the freed hour – COMMIT | Three bookings on Desk 102 |
| T7 | Room → MAINTENANCE cancels its future booking (trigger) | CANCELLED + reason |
| T8 | Dynamic hot-desk allocation | Best free desk |
| T9 | Cursor no-show job with simulated clock, then ROLLBACK | NO_SHOW shown, data untouched |

# 13. Concurrency Control

**How the exclusion constraint behaves under concurrency.** When session B inserts a booking that overlaps an *uncommitted* booking of session A, PostgreSQL cannot yet tell whether A's row will exist, so **B waits** for A's transaction to finish. If A commits, B fails with `conflicting key value violates exclusion constraint`. If A rolls back, B's insert succeeds. This is exactly the behaviour a unique index has, extended to "overlaps" instead of "equals". No explicit `SELECT … FOR UPDATE` is needed.

| Part | Session A | Session B | Outcome |
|---|---|---|---|
| 1 | Desk 102 10–12, holds 4 s, COMMIT | Desk 102 11–13 → **waits** | B: BOOKING_CONFLICT after A commits |
| 2 | Desk 105 10–12, holds 3 s, **ROLLBACK** | Desk 105 11–13 → **waits** | B: booked after A rolls back |
| 3 | DESK-106 then RM-NOVA | RM-NOVA then DESK-106 | **Deadlock detected**, one transaction aborted |
| 4 | Auto-allocate in BLR1-QUIET, holds 3 s | Auto-allocate same zone | B waits on A's desk, catches the violation, takes the *next* desk |

**Deadlock discussion.** Part 3 creates a wait-for cycle: A waits for B's room while B waits for A's desk. PostgreSQL's detector runs after `deadlock_timeout` (1 s), aborts one transaction with `deadlock detected`, and lets the other continue. Applications avoid this by booking multi-resource requests in a fixed order (e.g. ascending `workspace_id`, as Project 1 does) and by retrying the aborted transaction.

**BR2 under concurrency.** "One desk per employee" spans *different* rows (two desks), so the exclusion constraint cannot express it. The trigger serialises requests for the same employee with `pg_advisory_xact_lock(3, employee_id)`. Test TC-31 shows that a second session waits on this lock.

**Isolation level.** READ COMMITTED is sufficient because the constraint, not a snapshot read, decides conflicts. Evidence: `output/07_*.txt`, TC-30–TC-32, and `app/desk_booking_app.py`, which runs the race with two real threads.

# 14. Security

- **RBAC.** Five group roles. Employees have no INSERT on `booking`, so they can only book through procedures that apply BR2–BR6.
- **Row-level security.** `pol_own_bookings` shows an employee only the rows whose `employee_id` matches `current_setting('app.emp_code')`. Staff roles have a permissive policy.
- **Column privileges.** Security staff can read `booking(workspace_id, employee_id, period, status)`, but not `title`.
- **Append-only logs.** Even the admin role cannot UPDATE or DELETE `booking_audit` or `access_log`.
- **SQL injection.** `fn_find_rooms_unsafe` builds SQL by concatenation. A **UNION-based** payload, `x' UNION SELECT emp_code, email FROM employee --`, dumped employee e-mail addresses. `fn_find_rooms_safe` binds the value with `USING $1` and returned 0 rows. The Python app repeats the attack and the fix through psycopg2.

# 15. CO4 Extension

**Star schema.** `dw.fact_booking` has one row per booking. Its measures are booked and used hours, attendees, seat-fill %, lead time, and the flags no-show, cancelled and late-cancel. Its dimensions are date, hour, workspace (kind, sub-type, capacity, zone, floor, office, city) and employee (department, work mode, role – anonymised, no names). `dw.agg_daily_zone` is a pre-aggregated summary table for dashboards. `dw.sp_etl_refresh()` loads both, with SCD-1 dimension upserts and a run log. OLAP queries cover seat fill by room type, attendance by weekday × department for hybrid-work planning, and a CUBE of wasted hours.

**MongoDB.** `nosql/mongo_workspace_config.js` stores workspace configuration that varies by type: floor-plan coordinates, monitors and docks, AV codecs, alternative room layouts and IoT sensors. It also stores a stream of occupancy-sensor events. The script shows CRUD, a retention delete, unique and compound indexes, and pipelines for battery alerts, sensor-measured occupancy % and a `$lookup` join of events with room layouts.

| | PostgreSQL | MongoDB |
|---|---|---|
| Bookings, allocation | ✔ exclusion constraint, ACID, RLS | ✘ no cross-document overlap rule |
| Varying equipment / layout config | sparse columns or EAV | ✔ natural nested documents |
| High-volume sensor events | possible (time partitioning) | ✔ append-only collection |

**Cloud.** The scripts run on any managed PostgreSQL 14+ where `btree_gist` is allow-listed (RDS, Azure, Cloud SQL, Neon and Supabase all allow it). Run the Mongo script on Atlas.

# 16. Testing

{{TEST_RESULTS}}

# 17. Dataset

{{ROW_COUNTS}}

# 18. How to Run

1. PostgreSQL 14+ with the standard contrib extensions (`btree_gist`, optionally `dblink` for test TC-30/31).
2. `export PGHOST=… PGUSER=… PGPASSWORD=…` then `./run_all.sh` (database `p3_smart_office`).
3. Without Bash: run `sql/01`…`10` in order. For 07, start A and then B within one second, in two terminals.
4. Optional: `python app/desk_booking_app.py`, `mongosh nosql/mongo_workspace_config.js`.

# 19. Syllabus Coverage Checklist

| Requirement | Where |
|---|---|
| ≥ 10 normalised tables, ≥ 200 records | 14 tables; 10 000+ rows (section 17) |
| ER/EER incl. specialisation, weak entity, recursive relationship | Section 6 |
| FDs, 3NF/BCNF | Section 8 |
| DDL / DML / DCL / TCL | Files 01, 03, 08, 06 |
| All join types, subqueries, set ops, views, windows, CTEs (incl. recursive) | Files 04–05 |
| ≥ 2 triggers / ≥ 2 procedures / ≥ 1 function / ≥ 2 indexes / ≥ 3 transactions | 4 / 6 / 3 / 7 + GiST / 9 |
| Cursor | `sp_release_no_shows` |
| Two-session conflict + deadlock discussion | File 07, section 13 |
| RBAC, RLS, injection prevention | File 08, app |
| NoSQL / ETL / cloud | `nosql/`, file 09, section 15 |
| Tests of every type | File 10 |

# 20. Conclusion and Future Scope

Using range types and an exclusion constraint makes "no double booking" a property of the schema rather than of application code, and the two-session demo shows that it also holds under concurrency. Future work includes recurring bookings, neighbourhood-based team seating suggestions computed with window functions, PostGIS floor plans, and a live occupancy dashboard that merges sensor data from MongoDB with bookings.
