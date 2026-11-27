# PayTrack: Payroll & Attendance Management System

A DBMS project built in 5 sequential phases on **one** PostgreSQL schema, finished as a single connected application. The stack is a PostgreSQL backend (schema, PL/pgSQL, triggers, RLS) with a Flask web UI on top.

| Phase | What | Where |
|---|---|---|
| 1 | ER model, 3NF normalization, relational schema with PK/FK | `db/01_schema.sql`, `docs/PHASE1_DESIGN.md`, `docs/diagrams/er_diagram.png` |
| 2 | Salary and tax procedures, validation triggers, sample data (12 employees x Aug-Oct 2026) | `db/02_functions.sql`, `db/03_triggers.sql`, `db/04_seed.sql` |
| 3 | Attendance summary, salary slip and late-marks reports; indexes with EXPLAIN before/after | `db/05_reports.sql`, `db/06_indexes.sql`, `perf/benchmark.sh`, `docs/explain_before_after.txt` |
| 4 | RBAC (DB roles + row-level security), COMMIT/ROLLBACK, 45 automated tests | `db/07_security.sql`, `db/08_transactions_demo.sql`, `tests/`, `docs/TEST_RESULTS.md` |
| 5 | Role-based web UI on the same backend, report and screenshots | `app/`, `docs/screenshots/`, `docs/Project_Report.pdf` |

## Quick start

Requirements: PostgreSQL 15+ and Python 3.10+.

```bash
pip install -r requirements.txt

# 1. build the database (runs db/01 ... db/07 in order)
export PGHOST=localhost PGUSER=postgres          # a superuser, used only for setup
./setup_db.sh payroll_db

# 2. run the web app
export PGHOST=localhost PGDATABASE=payroll_db
python app/app.py                                 # http://localhost:5000

# 3. run the tests (builds a separate payroll_test DB)
pytest -v tests/

# optional
psql -d payroll_db -f perf/run_reports.sql        # Phase 3 report outputs
psql -d payroll_db -f db/08_transactions_demo.sql # COMMIT / ROLLBACK / SAVEPOINT demo
./perf/benchmark.sh                                # index before/after on 520k attendance rows
```

On Windows, run the SQL files in order with `psql -f` (or pgAdmin's Query Tool) instead of `setup_db.sh`.

### Demo logins

| Username | Password | Role | What they can do |
|---|---|---|---|
| `admin` | `Admin@123` | ADMIN | everything |
| `hr.priya` | `Hr@12345` | HR | everything |
| `emp003` ... `emp012` | `Emp@123` | EMPLOYEE | view own attendance and payslips; apply for leave |

## Architecture

```
Browser ──► Flask (app/app.py)
              │  login → fn_authenticate()            [DB role payroll_auth]
              │  HR/Admin request → connect as         [DB role payroll_hr]
              │  Employee request → connect as         [DB role payroll_employee]
              │                    + SET app.emp_id → Row-Level Security filters every query
              ▼
        PostgreSQL: tables · CHECK/UNIQUE/FK · triggers · procedures · views · RLS · audit_log
```

Access control is enforced **inside the database**. Even if a route forgot a permission check, an employee's connection physically cannot read another employee's rows or write to payroll. Tests U1-U12 prove this.

## Business rules implemented

* **Working day**: Monday to Friday, excluding rows in `holiday`.
* **Late**: check-in more than 10 minutes after the employee's `shift_start`.
* **Pay**: payable days = present + 0.5 × half-days + approved *paid* leave, capped at the days eligible after joining.
  * Gross = monthly CTC × payable / month working days.
  * PF = 12% of earned basic.
  * TDS = annual new-regime tax (standard deduction ₹75,000; zero tax up to ₹12 lakh taxable; slabs from 5% to 30%; 4% cess) divided by 12, capped so net pay is never negative.
* **Leave**: no overlapping pending/approved requests; yearly quota per paid type; approval is refused if the employee is already marked present on those days.
* **Attendance**: no future dates, no dates before joining, no duplicates, no PRESENT on approved leave, and no edits once that month's payroll is processed.

Tax slabs are sample values stored in `tax_slab` and can be edited without code changes.

## Repository layout

```
db/        SQL for every phase (run in numeric order)
app/       Flask app (db.py = connection-per-role + transaction helper)
tests/     pytest suite → writes docs/TEST_RESULTS.md
perf/      index benchmark + report runner
docs/      design doc, ER diagram, EXPLAIN output, test results, screenshots, PDF report
```
