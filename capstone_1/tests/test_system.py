"""Phase 4 - complete-system tests: valid, invalid, boundary, unauthorized
and transaction cases. Run with:  pytest -v tests/

Docstring format (parsed into docs/TEST_RESULTS.md):
    [CATEGORY] what is tested. Expected: expected outcome
"""
from decimal import Decimal

import psycopg2
import pytest

import db


# --------------------------------------------------------------------------- helpers
def one(conn, sql, params=None):
    with conn.cursor() as cur:
        cur.execute(sql, params)
        return cur.fetchone()


def run(conn, sql, params=None):
    with conn.cursor() as cur:
        cur.execute(sql, params)
        return cur.rowcount


def expect_error(conn, sql, params, needle, note, exc=psycopg2.Error):
    with pytest.raises(exc) as ei:
        run(conn, sql, params)
    msg = db.db_error_message(ei.value)
    note(f"{type(ei.value).__name__}: {msg}")
    assert needle in msg or needle == ei.value.pgcode, msg
    conn.rollback()


def annual_tax_reference(annual_gross):
    """Independent Python implementation of the FY 2026-27 new regime."""
    taxable = max(annual_gross - 75000, 0)
    if taxable <= 1200000:
        return 0.0
    slabs = [(0, 400000, 0), (400000, 800000, 5), (800000, 1200000, 10), (1200000, 1600000, 15),
             (1600000, 2000000, 20), (2000000, 2400000, 25), (2400000, None, 30)]
    tax = 0.0
    for lo, hi, rate in slabs:
        if taxable <= lo:
            break
        tax += (min(taxable, hi or taxable) - lo) * rate / 100
    return round(tax * 1.04, 2)


ATT_SQL = "INSERT INTO attendance (emp_id, att_date, check_in, check_out, status) VALUES (%s,%s,%s,%s,%s)"
LEAVE_SQL = ("INSERT INTO leave_request (emp_id, leave_type_id, start_date, end_date, status, reviewed_by) "
             "VALUES (%s,%s,%s,%s,%s,1)")


# =========================================================================== VALID
def test_valid_attendance_insert(hr, note):
    """[VALID] HR records a normal PRESENT entry for EMP012 on 2 Nov 2026 (unprocessed month).
    Expected: row inserted"""
    assert run(hr, ATT_SQL, (12, "2026-11-02", "09:58", "18:40", "PRESENT")) == 1
    note("1 row inserted")


def test_valid_salary_calculation_matches_reference(hr, note):
    """[VALID] fn_calculate_salary for EMP001, Oct 2026 equals an independent hand/Python calculation
    (17 payable of 20 working days, PF 12% of earned basic, slab TDS + 4% cess). Expected: gross 212500.00,
    PF 15300.00, TDS = reference, net = gross - PF - TDS"""
    r = one(hr, "SELECT * FROM fn_calculate_salary(1, '2026-10-01')")
    ref_tax = round(annual_tax_reference(250000 * 12) / 12, 2)
    assert r["gross_earnings"] == Decimal("212500.00")
    assert r["pf_deduction"] == Decimal("15300.00")
    assert float(r["tax_deduction"]) == ref_tax
    assert r["net_pay"] == r["gross_earnings"] - r["pf_deduction"] - r["tax_deduction"]
    note(f"gross {r['gross_earnings']}, PF {r['pf_deduction']}, TDS {r['tax_deduction']} (ref {ref_tax}), net {r['net_pay']}")


def test_valid_leave_apply_approve_and_paid_in_payroll(hr, note):
    """[VALID] Approved 2-day CL for EMP003 (16-17 Nov) is counted as paid leave in Nov salary.
    Expected: leave APPROVED, paid_leave_days = 2"""
    run(hr, LEAVE_SQL, (3, 1, "2026-11-16", "2026-11-17", "APPROVED"))
    r = one(hr, "SELECT paid_leave_days FROM fn_calculate_salary(3, '2026-11-01')")
    assert r["paid_leave_days"] == 2
    note(f"approved; paid_leave_days = {r['paid_leave_days']}")


def test_valid_salary_revision(hr, note):
    """[VALID] sp_revise_salary for EMP004 effective 1 Nov 2026. Expected: old structure closed on 31 Oct,
    new structure open-ended"""
    run(hr, "CALL sp_revise_salary(4, 50000, 20000, 13000, '2026-11-01')")
    with hr.cursor() as cur:
        cur.execute("SELECT basic, effective_from, effective_to FROM salary_structure WHERE emp_id=4 ORDER BY 2")
        rows = cur.fetchall()
    assert str(rows[0]["effective_to"]) == "2026-10-31" and rows[1]["effective_to"] is None
    note(f"{len(rows)} versions; old closed {rows[0]['effective_to']}, new basic {rows[1]['basic']}")


def test_valid_monthly_payroll_run(hr, note):
    """[VALID] sp_run_monthly_payroll for Nov 2026. Expected: one payroll row per active employee (12)"""
    r = one(hr, "CALL sp_run_monthly_payroll('2026-11-01', NULL)")
    n = one(hr, "SELECT COUNT(*) AS n FROM payroll WHERE pay_month='2026-11-01'")["n"]
    assert r["p_count"] == 12 and n == 12
    note(f"p_count={r['p_count']}, rows={n}")


def test_valid_tax_rebate_zero(hr, note):
    """[VALID] EMP004 annual gross 9,00,000 is under the 12L rebate limit. Expected: TDS = 0"""
    r = one(hr, "SELECT tax_deduction FROM fn_calculate_salary(4, '2026-10-01')")
    assert r["tax_deduction"] == 0
    note("TDS 0.00")


def test_valid_reports(hr, note):
    """[VALID] Phase 3 reports on Oct 2026 data. Expected: attendance summary has 12 employees; every
    late-mark row is >10 min late; salary slip returns exactly one row whose net matches payroll"""
    with hr.cursor() as cur:
        cur.execute("SELECT * FROM fn_attendance_summary('2026-10-01')")
        summ = cur.fetchall()
        cur.execute("SELECT * FROM fn_late_marks_report('2026-10-01','2026-10-31')")
        late = cur.fetchall()
        cur.execute("SELECT * FROM fn_salary_slip(1,'2026-10-01')")
        slip = cur.fetchall()
    assert len(summ) == 12
    assert all(r["avg_minutes_late"] > 10 for r in late)
    assert len(slip) == 1 and slip[0]["net_pay"] == one(hr, "SELECT net_pay FROM payroll WHERE emp_id=1 AND pay_month='2026-10-01'")["net_pay"]
    note(f"summary {len(summ)} rows, late report {len(late)} rows, slip net {slip[0]['net_pay']}")


# =========================================================================== INVALID
def test_invalid_negative_salary(hr, note):
    """[INVALID] Salary revision with basic = -5000. Expected: rejected by CHECK (basic > 0)"""
    expect_error(hr, "CALL sp_revise_salary(3, -5000, 0, 0, '2027-01-01')",
                 None, "salary_structure_basic_check", note)


def test_invalid_negative_hra(hr, note):
    """[INVALID] Salary revision with negative HRA. Expected: rejected by CHECK (hra >= 0)"""
    expect_error(hr, "CALL sp_revise_salary(3, 90000, -1, 0, '2027-01-01')", None, "salary_structure_hra_check", note)


def test_invalid_duplicate_attendance(hr, note):
    """[INVALID] Second attendance entry for EMP001 on 30 Oct 2026. Expected: ATT_DUPLICATE from trigger"""
    expect_error(hr, ATT_SQL, (1, "2026-10-30", "09:30", "18:00", "PRESENT"), "ATT_DUPLICATE", note)


def test_invalid_overlapping_leave(hr, note):
    """[INVALID] EMP005 applies 24-28 Sep 2026, overlapping approved EL 21-25 Sep. Expected: LEAVE_OVERLAP"""
    expect_error(hr, LEAVE_SQL, (5, 1, "2026-09-24", "2026-09-28", "PENDING"), "LEAVE_OVERLAP", note)


def test_invalid_checkout_before_checkin(hr, note):
    """[INVALID] Check-out 09:00 before check-in 10:00. Expected: ATT_TIME_ORDER"""
    expect_error(hr, ATT_SQL, (12, "2026-11-03", "10:00", "09:00", "PRESENT"), "ATT_TIME_ORDER", note)


def test_invalid_future_attendance(hr, note):
    """[INVALID] Attendance dated tomorrow. Expected: ATT_FUTURE"""
    expect_error(hr, ATT_SQL.replace("%s,%s,%s,%s,%s", "%s, CURRENT_DATE + 1, %s, %s, %s"),
                 (12, "09:30", "18:00", "PRESENT"), "ATT_FUTURE", note)


def test_invalid_attendance_before_joining(hr, note):
    """[INVALID] Attendance for EMP012 (joined 7 Sep 2026) on 1 Sep 2026. Expected: ATT_BEFORE_DOJ"""
    expect_error(hr, ATT_SQL, (12, "2026-09-01", "10:00", "18:00", "PRESENT"), "ATT_BEFORE_DOJ", note)


def test_invalid_present_on_approved_leave(hr, note):
    """[INVALID] Mark EMP003 PRESENT on a day of his approved leave. Expected: ATT_ON_LEAVE"""
    run(hr, LEAVE_SQL, (3, 1, "2026-11-16", "2026-11-17", "APPROVED"))
    expect_error(hr, ATT_SQL, (3, "2026-11-16", "09:30", "18:00", "PRESENT"), "ATT_ON_LEAVE", note)


def test_invalid_attendance_after_payroll_locked(hr, note):
    """[INVALID] Add attendance for EMP001 in Oct 2026 after Oct payroll is processed. Expected: ATT_LOCKED"""
    expect_error(hr, ATT_SQL, (1, "2026-10-31", "09:30", "18:00", "PRESENT"), "ATT_LOCKED", note)


def test_invalid_leave_end_before_start(hr, note):
    """[INVALID] Leave with end_date before start_date. Expected: LEAVE_DATES from trigger
    (also guarded by CHECK end_date >= start_date)"""
    expect_error(hr, LEAVE_SQL, (6, 1, "2026-11-20", "2026-11-18", "PENDING"), "LEAVE_DATES", note)


def test_invalid_overlapping_salary_period(hr, note):
    """[INVALID] Insert a second open salary structure overlapping the current one. Expected: SAL_OVERLAP"""
    expect_error(hr, "INSERT INTO salary_structure (emp_id, basic, effective_from) VALUES (3, 95000, '2026-06-01')",
                 None, "SAL_OVERLAP", note)


def test_invalid_backdated_revision(hr, note):
    """[INVALID] Salary revision dated before the current structure's start. Expected: exception, no change"""
    expect_error(hr, "CALL sp_revise_salary(3, 95000, 38000, 25000, '2026-01-01')", None, "must be after", note)


def test_invalid_status_value(hr, note):
    """[INVALID] Attendance status 'WFH' (not in domain). Expected: CHECK violation"""
    expect_error(hr, ATT_SQL, (12, "2026-11-04", "10:00", "18:00", "WFH"), "attendance_status_check", note)


def test_invalid_leave_quota_exceeded(hr, note):
    """[INVALID] Approve 10 working days of Sick Leave (quota 8/yr) for EMP007. Expected: LEAVE_QUOTA"""
    expect_error(hr, LEAVE_SQL, (7, 2, "2026-11-02", "2026-11-13", "APPROVED"), "LEAVE_QUOTA", note)


# =========================================================================== BOUNDARY
def test_boundary_late_grace_period(hr, note):
    """[BOUNDARY] Shift 10:00, grace 10 min: check-in 10:10:00 vs 10:10:01. Expected: 10:10:00 NOT late,
    10:10:01 late"""
    run(hr, ATT_SQL, (12, "2026-11-02", "10:10:00", "18:30", "PRESENT"))
    run(hr, ATT_SQL, (12, "2026-11-03", "10:10:01", "18:30", "PRESENT"))
    r = one(hr, "SELECT late_days, late_dates FROM fn_late_marks_report('2026-11-02','2026-11-03')")
    assert r["late_days"] == 1 and r["late_dates"] == "03-Nov"
    note(f"late_days={r['late_days']} on {r['late_dates']}")


def test_boundary_single_day_leave(hr, note):
    """[BOUNDARY] Leave with start_date = end_date. Expected: accepted, counts as exactly 1 working day"""
    run(hr, LEAVE_SQL, (6, 1, "2026-11-18", "2026-11-18", "APPROVED"))
    r = one(hr, "SELECT fn_leave_days(6, '2026-11-01', '2026-11-30', TRUE) AS d")
    assert r["d"] == 1
    note(f"leave days = {r['d']}")


def test_boundary_leave_quota_exact(hr, note):
    """[BOUNDARY] EMP006 takes exactly 8 CL days (quota 8), then 1 more. Expected: 8th day accepted,
    9th rejected with LEAVE_QUOTA"""
    run(hr, LEAVE_SQL, (6, 1, "2026-12-01", "2026-12-10", "APPROVED"))   # 8 working days
    note("8 days approved")
    expect_error(hr, LEAVE_SQL, (6, 1, "2026-12-11", "2026-12-11", "APPROVED"), "LEAVE_QUOTA", note)


def test_boundary_tax_rebate_cliff(hr, note):
    """[BOUNDARY] Annual gross 12,75,000 (taxable exactly 12L) vs 12,75,100. Expected: tax 0 at the limit;
    full slab tax (62,415.60) just above it"""
    a = one(hr, "SELECT fn_annual_tax(1275000, '2026-27') AS t")["t"]
    b = one(hr, "SELECT fn_annual_tax(1275100, '2026-27') AS t")["t"]
    assert a == 0 and float(b) == annual_tax_reference(1275100) == 62415.6
    note(f"{a} / {b}")


def test_boundary_minimum_basic(hr, note):
    """[BOUNDARY] basic = 0.01 (smallest positive) vs basic = 0. Expected: 0.01 accepted, 0 rejected"""
    run(hr, "CALL sp_revise_salary(3, 0.01, 0, 0, '2027-01-01')")
    hr.rollback()
    note("0.01 accepted")
    expect_error(hr, "CALL sp_revise_salary(3, 0, 0, 0, '2027-01-01')",
                 None, "salary_structure_basic_check", note)


def test_boundary_full_lop_month(hr, note):
    """[BOUNDARY] EMP001 has no attendance in Nov 2026 (100% loss of pay). Expected: gross 0, TDS clamped
    to 0, net pay 0 (never negative)"""
    r = one(hr, "SELECT * FROM fn_calculate_salary(1, '2026-11-01')")
    assert r["gross_earnings"] == 0 and r["tax_deduction"] == 0 and r["net_pay"] == 0
    note(f"gross {r['gross_earnings']}, tax {r['tax_deduction']}, net {r['net_pay']}, LOP {r['lop_days']}")


def test_boundary_attendance_today(hr, note):
    """[BOUNDARY] Attendance dated CURRENT_DATE (edge of the future-date rule). Expected: accepted"""
    assert run(hr, ATT_SQL.replace("%s,%s,%s,%s,%s", "%s, CURRENT_DATE, %s, %s, %s"),
               (12, "09:55", "18:30", "PRESENT")) == 1
    note("accepted")


def test_boundary_mid_month_joiner(hr, note):
    """[BOUNDARY] EMP012 joined Mon 7 Sep 2026. Expected: Sep eligible working days = 17 (not 21) and pay
    pro-rated on the full month (17/21 of CTC)"""
    r = one(hr, "SELECT working_days, gross_earnings FROM payroll WHERE emp_id=12 AND pay_month='2026-09-01'")
    assert r["working_days"] == 17 and r["gross_earnings"] == round(Decimal(68800) * 17 / 21, 2)
    note(f"working_days={r['working_days']}, gross={r['gross_earnings']}")


# =========================================================================== UNAUTHORIZED
def test_unauth_employee_sees_only_own_payroll(emp, note):
    """[UNAUTHORIZED] EMP004 runs SELECT * FROM payroll (no WHERE). Expected: RLS returns only emp_id 4 rows"""
    with emp.cursor() as cur:
        cur.execute("SELECT DISTINCT emp_id FROM payroll")
        ids = [r["emp_id"] for r in cur.fetchall()]
        cur.execute("SELECT COUNT(*) AS n FROM payroll WHERE emp_id = 1")
        other = cur.fetchone()["n"]
    assert ids == [4] and other == 0
    note(f"visible emp_ids={ids}; rows of EMP001 visible={other}")


def test_unauth_employee_update_payroll(emp, note):
    """[UNAUTHORIZED] Employee tries to raise own net pay. Expected: permission denied (42501)"""
    expect_error(emp, "UPDATE payroll SET net_pay = 999999 WHERE emp_id = 4", None, "permission denied", note)


def test_unauth_employee_insert_salary(emp, note):
    """[UNAUTHORIZED] Employee inserts a salary structure. Expected: permission denied"""
    expect_error(emp, "INSERT INTO salary_structure (emp_id, basic, effective_from) VALUES (4, 999999, '2027-01-01')",
                 None, "permission denied", note)


def test_unauth_employee_leave_for_other(emp, note):
    """[UNAUTHORIZED] EMP004 files a leave request on behalf of EMP001. Expected: row-level security violation"""
    expect_error(emp, "INSERT INTO leave_request (emp_id, leave_type_id, start_date, end_date) "
                      "VALUES (1, 1, '2026-12-21', '2026-12-21')", None, "row-level security", note)


def test_unauth_employee_self_approve_leave(emp, note):
    """[UNAUTHORIZED] Employee inserts own leave already marked APPROVED. Expected: permission denied on
    column status"""
    expect_error(emp, "INSERT INTO leave_request (emp_id, leave_type_id, start_date, end_date, status) "
                      "VALUES (4, 1, '2026-12-21', '2026-12-21', 'APPROVED')", None, "permission denied", note)


def test_unauth_employee_run_payroll(emp, note):
    """[UNAUTHORIZED] Employee calls sp_run_monthly_payroll. Expected: permission denied"""
    expect_error(emp, "CALL sp_run_monthly_payroll('2026-11-01', NULL)", None, "permission denied", note)


def test_unauth_employee_read_password_hashes(emp, note):
    """[UNAUTHORIZED] Employee reads app_user (password hashes). Expected: permission denied"""
    expect_error(emp, "SELECT * FROM app_user", None, "permission denied", note)


def test_unauth_hr_tamper_audit(hr, note):
    """[UNAUTHORIZED] HR tries to delete audit trail rows. Expected: permission denied (append-only)"""
    expect_error(hr, "DELETE FROM audit_log", None, "permission denied", note)


def test_unauth_employee_can_apply_own_leave(emp, note):
    """[UNAUTHORIZED] Control case: employee files own PENDING leave (allowed path). Expected: accepted"""
    assert run(emp, "INSERT INTO leave_request (emp_id, leave_type_id, start_date, end_date, reason) "
                    "VALUES (4, 1, '2026-12-21', '2026-12-21', 'test')") == 1
    note("accepted (status defaults to PENDING)")


def test_unauth_wrong_password(note):
    """[UNAUTHORIZED] Login with a wrong password. Expected: authentication returns no user"""
    assert db.authenticate("emp004", "wrong") is None
    assert db.authenticate("emp004", "Emp@123")["role"] == "EMPLOYEE"
    note("wrong -> None, correct -> EMPLOYEE")


def test_unauth_web_employee_opens_hr_page(client, note):
    """[UNAUTHORIZED] Employee logged into the web UI requests /hr/payroll and POSTs a payroll run.
    Expected: HTTP 403 for both"""
    client.post("/login", data={"username": "emp004", "password": "Emp@123"})
    g = client.get("/hr/payroll")
    p = client.post("/hr/payroll", data={"month": "2026-11"})
    assert g.status_code == 403 and p.status_code == 403
    note(f"GET {g.status_code}, POST {p.status_code}")


def test_unauth_web_other_payslip(client, note):
    """[UNAUTHORIZED] Employee changes the URL to view EMP001's payslip. Expected: HTTP 404 (RLS hides it)"""
    client.post("/login", data={"username": "emp004", "password": "Emp@123"})
    own = client.get("/payslip/4/2026-10")
    other = client.get("/payslip/1/2026-10")
    assert own.status_code == 200 and other.status_code == 404
    note(f"own {own.status_code}, other {other.status_code}")


def test_unauth_web_not_logged_in(client, note):
    """[UNAUTHORIZED] Anonymous request to /hr. Expected: redirect to /login"""
    r = client.get("/hr")
    assert r.status_code == 302 and "/login" in r.headers["Location"]
    note(f"{r.status_code} -> {r.headers['Location']}")


# =========================================================================== TRANSACTION
def test_txn_failed_revision_rolls_back(hr, note):
    """[TRANSACTION] sp_revise_salary closes the old row, then the new INSERT fails (negative basic) inside
    db.transaction(). Expected: ROLLBACK, old structure still open"""
    with pytest.raises(psycopg2.Error):
        with db.transaction(hr) as cur:
            cur.execute("CALL sp_revise_salary(3, -1, 0, 0, '2027-01-01')")
    r = one(hr, "SELECT effective_to FROM salary_structure WHERE emp_id=3")
    assert r["effective_to"] is None
    note("rolled back; current structure effective_to is still NULL")


def test_txn_payroll_run_all_or_nothing(hr, note):
    """[TRANSACTION] Nov payroll run where EMP011 has no salary for Nov (fails after 10 employees succeed).
    Expected: whole run rolled back, 0 Nov payroll rows"""
    run(hr, "UPDATE salary_structure SET effective_to='2026-10-31' WHERE emp_id=11")
    hr.commit()
    try:
        with pytest.raises(psycopg2.Error) as ei:
            with db.transaction(hr) as cur:
                cur.execute("CALL sp_run_monthly_payroll('2026-11-01', NULL)")
        n = one(hr, "SELECT COUNT(*) AS n FROM payroll WHERE pay_month='2026-11-01'")["n"]
        assert n == 0
        note(f"{db.db_error_message(ei.value)} -> rows kept: {n}")
    finally:
        run(hr, "UPDATE salary_structure SET effective_to=NULL WHERE emp_id=11")
        hr.commit()


def test_txn_commit_persists(hr, note):
    """[TRANSACTION] Successful payroll regeneration for EMP003 Oct inside db.transaction(). Expected: COMMIT
    persists, visible from a NEW connection, audit row written"""
    before = one(hr, "SELECT COUNT(*) AS n FROM audit_log WHERE table_name='payroll'")["n"]
    with db.transaction(hr) as cur:
        cur.execute("CALL sp_generate_payroll(3, '2026-10-01')")
    other = db.connect("HR", 1, "pytest-check")
    try:
        after = one(other, "SELECT COUNT(*) AS n FROM audit_log WHERE table_name='payroll'")["n"]
    finally:
        other.close()
    assert after == before + 1
    note(f"audit rows {before} -> {after} seen from a second session")
