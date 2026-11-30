# Project 3 – Smart Office Seat & Co-working Space Allocation System

DBMS capstone (ETCCMS304), implemented in **PostgreSQL 14+**. Double booking is prevented declaratively with a range-type **exclusion constraint**. The project also includes a MongoDB extension and a Python two-thread race demo.

## Folder structure

```
sql/
  01_schema.sql                        14 tables, tsrange + EXCLUDE constraint, EER sub-types (DESK/ROOM)
  02_functions_procedures_triggers.sql 3 functions, 6 procedures (1 cursor), 4 triggers
  03_seed_data.sql                     8 weeks history + 2 weeks ahead (relative to today)
  04_views_indexes.sql                 5 views, 7 indexes (expression / partial), GiST plan
  05_queries.sql                       19 complex query groups
  06_transactions.sql                  Desk-102 challenge, SAVEPOINT, check-in/out, maintenance
  07_concurrency_session_A.sql         4-part two-session demo (wait/commit, wait/rollback, deadlock, auto-allocation)
  07_concurrency_session_B.sql
  08_security_rbac.sql                 RBAC, RLS, column privileges, UNION-injection demo
  09_star_schema_etl.sql               star schema + summary table + ETL (CO4)
  10_test_cases.sql                    32 automated tests
nosql/mongo_workspace_config.js        MongoDB config documents + IoT occupancy events (CO4)
app/desk_booking_app.py                Python: injection demo + real two-thread race for Desk 102
docs/Project_Report.docx               full report
docs/er_diagram.png / .dot             ER diagram
output/                                sample output of every script
run_all.sh                             builds and demonstrates everything
```

## Quick start

```bash
export PGHOST=localhost PGUSER=postgres PGPASSWORD=yourpassword
./run_all.sh                 # creates database p3_smart_office
```

Requires the `btree_gist` extension, which ships with PostgreSQL. The schema script runs `CREATE EXTENSION IF NOT EXISTS btree_gist`. Without Bash, run `sql/01` … `sql/10` in order. For file 07, use two terminals and start B within one second of A.

`ERROR` lines in the output of files 06, 07 and 08 are expected. They are the negative demonstrations: the overlapping desk, over-capacity room, deadlock victim and permission-denied tests.

## Mandatory challenge (brief §8)

Desk 102 cannot be held by A 10:00–12:00 and by B 11:00–13:00. See `06_transactions.sql` T1–T3, `07_concurrency_session_A/B.sql` part 1 (B waits for A, then fails), and report section 13, which covers the isolation level, locking and deadlocks.

## Optional parts

```bash
pip install psycopg2-binary && PGDATABASE=p3_smart_office python app/desk_booking_app.py
mongosh nosql/mongo_workspace_config.js
```
