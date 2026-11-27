# Phase 4 - Test Results

Run: 2026-11-27 23:34  |  Database: `payroll_test` (rebuilt from scripts)  |  **45/45 passed**

Each test runs in its own transaction which is rolled back afterwards, so tests are independent.

## Valid cases

| # | Test | What is tested | Expected | Actual (observed) | Result |
|---|------|----------------|----------|-------------------|--------|
| V1 | `test_valid_attendance_insert` | HR records a normal PRESENT entry for EMP012 on 2 Nov 2026 (unprocessed month). | row inserted | 1 row inserted | ✅ PASS |
| V2 | `test_valid_salary_calculation_matches_reference` | fn_calculate_salary for EMP001, Oct 2026 equals an independent hand/Python calculation (17 payable of 20 working days, PF 12% of earned basic, slab TDS + 4% cess). | gross 212500.00, PF 15300.00, TDS = reference, net = gross - PF - TDS | gross 212500.00, PF 15300.00, TDS 39650.00 (ref 39650.0), net 157550.00 | ✅ PASS |
| V3 | `test_valid_leave_apply_approve_and_paid_in_payroll` | Approved 2-day CL for EMP003 (16-17 Nov) is counted as paid leave in Nov salary. | leave APPROVED, paid_leave_days = 2 | approved; paid_leave_days = 2 | ✅ PASS |
| V4 | `test_valid_salary_revision` | sp_revise_salary for EMP004 effective 1 Nov 2026. | old structure closed on 31 Oct, new structure open-ended | 2 versions; old closed 2026-10-31, new basic 50000.00 | ✅ PASS |
| V5 | `test_valid_monthly_payroll_run` | sp_run_monthly_payroll for Nov 2026. | one payroll row per active employee (12) | p_count=12, rows=12 | ✅ PASS |
| V6 | `test_valid_tax_rebate_zero` | EMP004 annual gross 9,00,000 is under the 12L rebate limit. | TDS = 0 | TDS 0.00 | ✅ PASS |
| V7 | `test_valid_reports` | Phase 3 reports on Oct 2026 data. | attendance summary has 12 employees; every late-mark row is >10 min late; salary slip returns exactly one row whose net matches payroll | summary 12 rows, late report 12 rows, slip net 157550.00 | ✅ PASS |

## Invalid cases

| # | Test | What is tested | Expected | Actual (observed) | Result |
|---|------|----------------|----------|-------------------|--------|
| I1 | `test_invalid_negative_salary` | Salary revision with basic = -5000. | rejected by CHECK (basic > 0) | CheckViolation: new row for relation "salary_structure" violates check constraint "salary_structure_basic_check" | ✅ PASS |
| I2 | `test_invalid_negative_hra` | Salary revision with negative HRA. | rejected by CHECK (hra >= 0) | CheckViolation: new row for relation "salary_structure" violates check constraint "salary_structure_hra_check" | ✅ PASS |
| I3 | `test_invalid_duplicate_attendance` | Second attendance entry for EMP001 on 30 Oct 2026. | ATT_DUPLICATE from trigger | RaiseException: ATT_DUPLICATE: attendance for EMP001 on 2026-10-30 already recorded | ✅ PASS |
| I4 | `test_invalid_overlapping_leave` | EMP005 applies 24-28 Sep 2026, overlapping approved EL 21-25 Sep. | LEAVE_OVERLAP | RaiseException: LEAVE_OVERLAP: 2026-09-24 to 2026-09-28 overlaps APPROVED leave #3 (2026-09-21 to 2026-09-25) | ✅ PASS |
| I5 | `test_invalid_checkout_before_checkin` | Check-out 09:00 before check-in 10:00. | ATT_TIME_ORDER | RaiseException: ATT_TIME_ORDER: check-out 09:00:00 must be after check-in 10:00:00 | ✅ PASS |
| I6 | `test_invalid_future_attendance` | Attendance dated tomorrow. | ATT_FUTURE | RaiseException: ATT_FUTURE: attendance date 2026-11-28 is in the future | ✅ PASS |
| I7 | `test_invalid_attendance_before_joining` | Attendance for EMP012 (joined 7 Sep 2026) on 1 Sep 2026. | ATT_BEFORE_DOJ | RaiseException: ATT_BEFORE_DOJ: 2026-09-01 is before joining date 2026-09-07 | ✅ PASS |
| I8 | `test_invalid_present_on_approved_leave` | Mark EMP003 PRESENT on a day of his approved leave. | ATT_ON_LEAVE | RaiseException: ATT_ON_LEAVE: EMP003 has approved leave on 2026-11-16 | ✅ PASS |
| I9 | `test_invalid_attendance_after_payroll_locked` | Add attendance for EMP001 in Oct 2026 after Oct payroll is processed. | ATT_LOCKED | RaiseException: ATT_LOCKED: payroll for EMP001 already processed for Oct 2026 | ✅ PASS |
| I10 | `test_invalid_leave_end_before_start` | Leave with end_date before start_date. | LEAVE_DATES from trigger (also guarded by CHECK end_date >= start_date) | RaiseException: LEAVE_DATES: end date 2026-11-18 is before start date 2026-11-20 | ✅ PASS |
| I11 | `test_invalid_overlapping_salary_period` | Insert a second open salary structure overlapping the current one. | SAL_OVERLAP | RaiseException: SAL_OVERLAP: salary period for employee 3 overlaps an existing structure | ✅ PASS |
| I12 | `test_invalid_backdated_revision` | Salary revision dated before the current structure's start. | exception, no change | RaiseException: Revision date 2026-01-01 must be after current structure start 2026-04-01 | ✅ PASS |
| I13 | `test_invalid_status_value` | Attendance status 'WFH' (not in domain). | CHECK violation | CheckViolation: new row for relation "attendance" violates check constraint "attendance_status_check" | ✅ PASS |
| I14 | `test_invalid_leave_quota_exceeded` | Approve 10 working days of Sick Leave (quota 8/yr) for EMP007. | LEAVE_QUOTA | RaiseException: LEAVE_QUOTA: SL quota 8 days, used 0, requested 10 | ✅ PASS |

## Boundary cases

| # | Test | What is tested | Expected | Actual (observed) | Result |
|---|------|----------------|----------|-------------------|--------|
| B1 | `test_boundary_late_grace_period` | Shift 10:00, grace 10 min: check-in 10:10:00 vs 10:10:01. | 10:10:00 NOT late, 10:10:01 late | late_days=1 on 03-Nov | ✅ PASS |
| B2 | `test_boundary_single_day_leave` | Leave with start_date = end_date. | accepted, counts as exactly 1 working day | leave days = 1 | ✅ PASS |
| B3 | `test_boundary_leave_quota_exact` | EMP006 takes exactly 8 CL days (quota 8), then 1 more. | 8th day accepted, 9th rejected with LEAVE_QUOTA | 8 days approved; RaiseException: LEAVE_QUOTA: CL quota 8 days, used 8, requested 1 | ✅ PASS |
| B4 | `test_boundary_tax_rebate_cliff` | Annual gross 12,75,000 (taxable exactly 12L) vs 12,75,100. | tax 0 at the limit; full slab tax (62,415.60) just above it | 0 / 62415.60 | ✅ PASS |
| B5 | `test_boundary_minimum_basic` | basic = 0.01 (smallest positive) vs basic = 0. | 0.01 accepted, 0 rejected | 0.01 accepted; CheckViolation: new row for relation "salary_structure" violates check constraint "salary_structure_basic_check" | ✅ PASS |
| B6 | `test_boundary_full_lop_month` | EMP001 has no attendance in Nov 2026 (100% loss of pay). | gross 0, TDS clamped to 0, net pay 0 (never negative) | gross 0.00, tax 0.00, net 0.00, LOP 21 | ✅ PASS |
| B7 | `test_boundary_attendance_today` | Attendance dated CURRENT_DATE (edge of the future-date rule). | accepted | accepted | ✅ PASS |
| B8 | `test_boundary_mid_month_joiner` | EMP012 joined Mon 7 Sep 2026. | Sep eligible working days = 17 (not 21) and pay pro-rated on the full month (17/21 of CTC) | working_days=17.0, gross=55695.24 | ✅ PASS |

## Unauthorized cases

| # | Test | What is tested | Expected | Actual (observed) | Result |
|---|------|----------------|----------|-------------------|--------|
| U1 | `test_unauth_employee_sees_only_own_payroll` | EMP004 runs SELECT * FROM payroll (no WHERE). | RLS returns only emp_id 4 rows | visible emp_ids=[4]; rows of EMP001 visible=0 | ✅ PASS |
| U2 | `test_unauth_employee_update_payroll` | Employee tries to raise own net pay. | permission denied (42501) | InsufficientPrivilege: permission denied for table payroll | ✅ PASS |
| U3 | `test_unauth_employee_insert_salary` | Employee inserts a salary structure. | permission denied | InsufficientPrivilege: permission denied for table salary_structure | ✅ PASS |
| U4 | `test_unauth_employee_leave_for_other` | EMP004 files a leave request on behalf of EMP001. | row-level security violation | InsufficientPrivilege: new row violates row-level security policy for table "leave_request" | ✅ PASS |
| U5 | `test_unauth_employee_self_approve_leave` | Employee inserts own leave already marked APPROVED. | permission denied on column status | InsufficientPrivilege: permission denied for table leave_request | ✅ PASS |
| U6 | `test_unauth_employee_run_payroll` | Employee calls sp_run_monthly_payroll. | permission denied | InsufficientPrivilege: permission denied for procedure sp_run_monthly_payroll | ✅ PASS |
| U7 | `test_unauth_employee_read_password_hashes` | Employee reads app_user (password hashes). | permission denied | InsufficientPrivilege: permission denied for table app_user | ✅ PASS |
| U8 | `test_unauth_hr_tamper_audit` | HR tries to delete audit trail rows. | permission denied (append-only) | InsufficientPrivilege: permission denied for table audit_log | ✅ PASS |
| U9 | `test_unauth_employee_can_apply_own_leave` | Control case: employee files own PENDING leave (allowed path). | accepted | accepted (status defaults to PENDING) | ✅ PASS |
| U10 | `test_unauth_wrong_password` | Login with a wrong password. | authentication returns no user | wrong -> None, correct -> EMPLOYEE | ✅ PASS |
| U11 | `test_unauth_web_employee_opens_hr_page` | Employee logged into the web UI requests /hr/payroll and POSTs a payroll run. | HTTP 403 for both | GET 403, POST 403 | ✅ PASS |
| U12 | `test_unauth_web_other_payslip` | Employee changes the URL to view EMP001's payslip. | HTTP 404 (RLS hides it) | own 200, other 404 | ✅ PASS |
| U13 | `test_unauth_web_not_logged_in` | Anonymous request to /hr. | redirect to /login | 302 -> /login?next=/hr | ✅ PASS |

## Transaction cases

| # | Test | What is tested | Expected | Actual (observed) | Result |
|---|------|----------------|----------|-------------------|--------|
| T1 | `test_txn_failed_revision_rolls_back` | sp_revise_salary closes the old row, then the new INSERT fails (negative basic) inside db.transaction(). | ROLLBACK, old structure still open | rolled back; current structure effective_to is still NULL | ✅ PASS |
| T2 | `test_txn_payroll_run_all_or_nothing` | Nov payroll run where EMP011 has no salary for Nov (fails after 10 employees succeed). | whole run rolled back, 0 Nov payroll rows | No salary structure for employee 11 in Nov 2026 -> rows kept: 0 | ✅ PASS |
| T3 | `test_txn_commit_persists` | Successful payroll regeneration for EMP003 Oct inside db.transaction(). | COMMIT persists, visible from a NEW connection, audit row written | audit rows 35 -> 36 seen from a second session | ✅ PASS |
