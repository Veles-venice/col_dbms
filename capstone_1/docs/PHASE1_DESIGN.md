# Phase 1 - Data Modeling & Schema Design

![ER diagram](diagrams/er_diagram.png)

## 1. Entities

| Entity | Purpose | Key attributes |
|---|---|---|
| **Employee** | Person on the payroll | emp_code, name, email, department, designation, manager, joining date, shift start, status |
| **Attendance** | One row per employee per working day | att_date, check_in, check_out, status (PRESENT / HALF_DAY / ABSENT) |
| **Leave** (`leave_type`, `leave_request`) | Leave policy and requests | type quota and paid flag; request dates, status, reviewer |
| **Salary** (`salary_structure`) | Versioned pay structure | basic, HRA, allowances, PF %, effective_from / effective_to |
| **Payroll** | Processed pay for an employee and month | working / present / paid-leave / LOP days, gross, PF, TDS, net |
| Supporting | `department`, `designation`, `holiday`, `tax_regime`, `tax_slab`, `app_user`, `audit_log` | Lookups, tax configuration, login and audit |

## 2. Relationships and cardinalities

| Relationship | Cardinality | Implemented by |
|---|---|---|
| Department **employs** Employee | 1 : N (each employee belongs to exactly 1 department) | `employee.dept_id` FK NOT NULL |
| Designation **held by** Employee | 1 : N | `employee.desig_id` FK NOT NULL |
| Employee **manages** Employee | 1 : N, recursive, optional | `employee.manager_id` FK NULL |
| Employee **records** Attendance | 1 : N, at most 1 per day | FK + `UNIQUE(emp_id, att_date)` |
| Employee **applies for** Leave request | 1 : N | `leave_request.emp_id` |
| Employee **reviews** Leave request | 1 : N, optional | `leave_request.reviewed_by` |
| Leave type **categorises** Leave request | 1 : N | `leave_request.leave_type_id` |
| Employee **is paid by** Salary structure | 1 : N (history of versions) | FK + `UNIQUE(emp_id, effective_from)` + non-overlap trigger |
| Employee **receives** Payroll | 1 : N, exactly 1 per month | FK + `UNIQUE(emp_id, pay_month)` |
| Salary structure **applied in** Payroll | 1 : N | `payroll.salary_id` (shows which version was used) |
| Tax regime **has** Tax slab | 1 : N | `tax_slab.regime_id` |
| Employee **logs in as** App user | 1 : 0..1 | `app_user.emp_id` UNIQUE |

## 3. Normalization (to 3NF and in practice BCNF)

**Starting point (unnormalised).** One "payroll sheet" row per employee and month:
`emp_code, name, dept_name, dept_location, designation, grade, basic, hra, allowances, {day1_in, day1_out, ... day31_in, day31_out}, {leave1_type, leave1_from, ...}, tax_rates..., gross, net`

**1NF.** Remove repeating groups. Daily punches become `attendance(emp_id, att_date, ...)`, leaves become `leave_request(...)` and tax slabs become `tax_slab(...)`. Every attribute is atomic.

**2NF.** Remove partial dependencies on composite keys. In `attendance(emp_id, att_date)`, the employee's name and department depend on `emp_id` alone, so they move to `employee`. In the monthly sheet keyed by `(emp_id, month)`, the salary components depend only on the employee and the effective date, so they move to the versioned `salary_structure`. `payroll` keeps only the facts that depend on the full `(emp_id, pay_month)` key.

**3NF.** Remove transitive dependencies:
* `emp_id -> dept_id -> dept_name, location` gives a separate `department` table.
* `emp_id -> desig_id -> title, grade` gives a separate `designation` table.
* `leave_request -> leave_type_id -> quota, is_paid` gives a separate `leave_type` table.
* `financial_year -> std_deduction, rebate_limit, cess` gives `tax_regime`, and the slabs go to `tax_slab`.

Every table now has only its key (plus candidate keys such as `emp_code`, `email` and `username`) as determinants. That satisfies BCNF.

**Deliberate, controlled redundancy.** `payroll` stores computed figures (days, gross, PF, TDS, net). This is an intentional **snapshot**: a payslip must not change when attendance, salary or tax rules are edited later. Two safeguards keep it consistent:
1. Payroll is written only by `sp_generate_payroll`.
2. A trigger locks attendance for months whose payroll is already processed.

## 4. Why this design suits payroll and attendance logic

* **Salary history is versioned** (`effective_from/to`). Revisions never overwrite old pay, so past payslips stay reproducible, and `payroll.salary_id` records which version was used.
* **Tax rules are data, not code.** A new financial year or new slabs means only an INSERT.
* **Holidays are a table**, so working-day calculations follow the company calendar.
* **Per-employee shift start** lets the late-marks rule vary by shift.
* **Integrity sits in the database**, not only in the app: CHECK constraints (non-negative pay, valid statuses, `end >= start`), UNIQUE (one attendance per day, one payroll per month) and triggers for the rules constraints cannot express.

## 5. Data dictionary (main constraints)

| Table | Constraint | Rule |
|---|---|---|
| salary_structure | `basic > 0`, `hra >= 0`, `allowances >= 0`, `pf_percent 0-100` | no negative pay |
| attendance | `status IN (PRESENT, HALF_DAY, ABSENT)`; `check_out > check_in`; `UNIQUE(emp_id, att_date)` | one valid entry per day |
| leave_request | `end_date >= start_date`; status domain | valid ranges |
| payroll | `pay_month` is the 1st of the month; all amounts `>= 0`; `UNIQUE(emp_id, pay_month)` | net pay never negative |
| employee | `manager_id <> emp_id`; status domain; unique code and email | |
| app_user | `role IN (ADMIN, HR, EMPLOYEE)`; an EMPLOYEE must be linked to an employee | |
