"""Phase 5 - Role-based web interface for the Payroll & Attendance system.

HR/Admin : manage employees, attendance, leave, salary revisions, payroll, reports
Employee : view own attendance, payslips and leave; apply for leave

Run:  python app/app.py      (then open http://localhost:5000)
"""
import logging
import os
from datetime import date
from functools import wraps

import psycopg2
from flask import (Flask, abort, flash, g, redirect, render_template, request,
                   session, url_for)

try:
    from . import db
except ImportError:          # executed as a script
    import db

app = Flask(__name__)
app.secret_key = os.getenv("FLASK_SECRET", "change-me-in-production")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("payroll")

HR_ROLES = ("ADMIN", "HR")
DEFAULT_MONTH = "2026-10"


# --------------------------------------------------------------------------
# helpers
# --------------------------------------------------------------------------
def month_arg(name="month"):
    """'YYYY-MM' from query string -> first day of month (date)."""
    raw = request.values.get(name) or DEFAULT_MONTH
    try:
        y, m = map(int, raw.split("-")[:2])
        return date(y, m, 1)
    except ValueError:
        abort(400, "Invalid month")


def require_role(*roles):
    def deco(fn):
        @wraps(fn)
        def wrapper(*a, **kw):
            user = session.get("user")
            if not user:
                return redirect(url_for("login", next=request.path))
            if user["role"] not in roles:
                log.warning("UNAUTHORIZED %s (%s) tried %s", user["username"], user["role"], request.path)
                abort(403)
            return fn(*a, **kw)
        return wrapper
    return deco


def conn():
    """Per-request DB connection using the user's mapped PostgreSQL role."""
    if "conn" not in g:
        u = session["user"]
        g.conn = db.connect(u["role"], u["emp_id"], u["username"])
    return g.conn


def query(sql, params=None, one=False):
    with conn().cursor() as cur:
        cur.execute(sql, params)
        rows = cur.fetchall() if cur.description else []
    conn().commit()
    return (rows[0] if rows else None) if one else rows


@app.teardown_appcontext
def close_conn(_exc):
    c = g.pop("conn", None)
    if c is not None:
        c.close()


@app.context_processor
def inject():
    return {"user": session.get("user"), "HR_ROLES": HR_ROLES}


@app.template_filter("inr")
def inr(v):
    return "—" if v is None else f"₹{float(v):,.2f}"


@app.errorhandler(403)
def forbidden(_e):
    return render_template("error.html", code=403,
                           msg="You do not have permission to access this page."), 403


@app.errorhandler(404)
def not_found(_e):
    return render_template("error.html", code=404, msg="Record not found."), 404


# --------------------------------------------------------------------------
# auth
# --------------------------------------------------------------------------
@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        u = db.authenticate(request.form["username"].strip(), request.form["password"])
        if u:
            session["user"] = dict(u)
            log.info("LOGIN %s role=%s", u["username"], u["role"])
            return redirect(url_for("home"))
        flash("Invalid username or password", "error")
    return render_template("login.html")


@app.route("/logout")
def logout():
    session.clear()
    return redirect(url_for("login"))


@app.route("/")
def home():
    u = session.get("user")
    if not u:
        return redirect(url_for("login"))
    return redirect(url_for("hr_dashboard" if u["role"] in HR_ROLES else "my_dashboard"))


# --------------------------------------------------------------------------
# HR / ADMIN
# --------------------------------------------------------------------------
@app.route("/hr")
@require_role(*HR_ROLES)
def hr_dashboard():
    m = month_arg()
    stats = query("""SELECT (SELECT COUNT(*) FROM employee WHERE status='ACTIVE') AS active,
                            (SELECT COUNT(*) FROM leave_request WHERE status='PENDING') AS pending,
                            (SELECT COUNT(*) FROM payroll WHERE pay_month=%s) AS processed,
                            (SELECT COALESCE(SUM(net_pay),0) FROM payroll WHERE pay_month=%s) AS net""",
                  (m, m), one=True)
    cost = query("SELECT * FROM vw_payroll_cost_by_dept WHERE pay_month=%s ORDER BY dept_name", (m,))
    return render_template("hr_dashboard.html", stats=stats, cost=cost, month=m)


@app.route("/hr/employees")
@require_role(*HR_ROLES)
def employees():
    rows = query("""SELECT e.*, d.dept_name, g.title, s.basic, s.hra, s.allowances
                    FROM employee e JOIN department d USING (dept_id) JOIN designation g USING (desig_id)
                    LEFT JOIN salary_structure s ON s.emp_id = e.emp_id AND s.effective_to IS NULL
                    ORDER BY e.emp_code""")
    return render_template("employees.html", rows=rows,
                           depts=query("SELECT * FROM department ORDER BY dept_name"),
                           desigs=query("SELECT * FROM designation ORDER BY title"))


@app.route("/hr/employees/new", methods=["POST"])
@require_role(*HR_ROLES)
def employee_new():
    f = request.form
    try:
        # employee + first salary structure + login account = ONE transaction
        with db.transaction(conn()) as cur:
            cur.execute("""INSERT INTO employee (emp_code, first_name, last_name, email, phone, dept_id,
                                                 desig_id, date_of_joining, shift_start)
                           VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s) RETURNING emp_id""",
                        (f["emp_code"], f["first_name"], f["last_name"], f["email"], f.get("phone") or None,
                         f["dept_id"], f["desig_id"], f["date_of_joining"], f.get("shift_start") or "09:30"))
            emp_id = cur.fetchone()["emp_id"]
            cur.execute("""INSERT INTO salary_structure (emp_id, basic, hra, allowances, effective_from)
                           VALUES (%s,%s,%s,%s,%s)""",
                        (emp_id, f["basic"], f.get("hra") or 0, f.get("allowances") or 0, f["date_of_joining"]))
            cur.execute("""INSERT INTO app_user (username, password_hash, role, emp_id)
                           VALUES (lower(%s), crypt(%s, gen_salt('bf', 8)), 'EMPLOYEE', %s)""",
                        (f["emp_code"], f.get("password") or "Emp@123", emp_id))
        flash(f"Employee {f['emp_code']} created (login: {f['emp_code'].lower()})", "ok")
    except psycopg2.Error as e:
        flash(f"Not saved - transaction rolled back: {db.db_error_message(e)}", "error")
    return redirect(url_for("employees"))


@app.route("/hr/attendance", methods=["GET", "POST"])
@require_role(*HR_ROLES)
def attendance():
    if request.method == "POST":
        f = request.form
        try:
            with db.transaction(conn()) as cur:
                cur.execute("""INSERT INTO attendance (emp_id, att_date, check_in, check_out, status)
                               VALUES (%s,%s,%s,%s,%s)""",
                            (f["emp_id"], f["att_date"], f.get("check_in") or None,
                             f.get("check_out") or None, f["status"]))
            flash("Attendance recorded", "ok")
        except psycopg2.Error as e:
            flash(db.db_error_message(e), "error")
        return redirect(url_for("attendance", day=f["att_date"]))
    day = request.args.get("day") or "2026-10-30"
    rows = query("""SELECT e.emp_id, e.emp_code, e.first_name || ' ' || e.last_name AS name, e.shift_start,
                           a.status, a.check_in, a.check_out,
                           (a.check_in > e.shift_start + interval '10 minutes') AS late,
                           l.status AS leave_status
                    FROM employee e
                    LEFT JOIN attendance a ON a.emp_id = e.emp_id AND a.att_date = %s
                    LEFT JOIN leave_request l ON l.emp_id = e.emp_id AND l.status='APPROVED'
                                              AND %s BETWEEN l.start_date AND l.end_date
                    WHERE e.date_of_joining <= %s ORDER BY e.emp_code""", (day, day, day))
    return render_template("attendance.html", rows=rows, day=day,
                           emps=query("SELECT emp_id, emp_code, first_name FROM employee WHERE status='ACTIVE' ORDER BY emp_code"))


@app.route("/hr/leaves")
@require_role(*HR_ROLES)
def leaves():
    rows = query("""SELECT l.*, e.emp_code, e.first_name || ' ' || e.last_name AS name, t.code,
                           fn_working_days_between(l.start_date, l.end_date) AS days
                    FROM leave_request l JOIN employee e USING (emp_id) JOIN leave_type t USING (leave_type_id)
                    ORDER BY (l.status='PENDING') DESC, l.start_date DESC""")
    return render_template("leaves_hr.html", rows=rows)


@app.route("/hr/leaves/<int:leave_id>/<action>", methods=["POST"])
@require_role(*HR_ROLES)
def leave_decide(leave_id, action):
    status = {"approve": "APPROVED", "reject": "REJECTED"}.get(action) or abort(400)
    try:
        with db.transaction(conn()) as cur:
            cur.execute("UPDATE leave_request SET status=%s, reviewed_by=%s WHERE leave_id=%s AND status='PENDING'",
                        (status, session["user"]["emp_id"], leave_id))
            if cur.rowcount != 1:
                raise ValueError("Leave is no longer pending")
        flash(f"Leave #{leave_id} {status.lower()}", "ok")
    except (psycopg2.Error, ValueError) as e:
        flash(db.db_error_message(e) if isinstance(e, psycopg2.Error) else str(e), "error")
    return redirect(url_for("leaves"))


@app.route("/hr/salary/<int:emp_id>", methods=["GET", "POST"])
@require_role(*HR_ROLES)
def salary(emp_id):
    if request.method == "POST":
        f = request.form
        try:
            with db.transaction(conn()) as cur:
                cur.execute("CALL sp_revise_salary(%s,%s,%s,%s,%s)",
                            (emp_id, f["basic"], f["hra"], f["allowances"], f["effective_from"]))
            flash("Salary revised (COMMIT)", "ok")
        except psycopg2.Error as e:
            flash(f"Revision failed - ROLLBACK: {db.db_error_message(e)}", "error")
        return redirect(url_for("salary", emp_id=emp_id))
    emp = query("SELECT * FROM employee WHERE emp_id=%s", (emp_id,), one=True) or abort(404)
    hist = query("SELECT * FROM salary_structure WHERE emp_id=%s ORDER BY effective_from DESC", (emp_id,))
    return render_template("salary.html", emp=emp, hist=hist)


@app.route("/hr/payroll", methods=["GET", "POST"])
@require_role(*HR_ROLES)
def payroll():
    m = month_arg()
    if request.method == "POST":
        try:
            with db.transaction(conn(), isolation="REPEATABLE READ") as cur:
                cur.execute("CALL sp_run_monthly_payroll(%s, NULL)", (m,))
                n = cur.fetchone()["p_count"]
            flash(f"Payroll for {m:%b %Y} processed for {n} employees (COMMIT)", "ok")
        except psycopg2.Error as e:
            flash(f"Payroll run aborted - ROLLBACK, nothing saved: {db.db_error_message(e)}", "error")
        return redirect(url_for("payroll", month=f"{m:%Y-%m}"))
    rows = query("""SELECT p.*, e.emp_code, e.first_name || ' ' || e.last_name AS name
                    FROM payroll p JOIN employee e USING (emp_id) WHERE pay_month=%s ORDER BY e.emp_code""", (m,))
    return render_template("payroll.html", rows=rows, month=m)


@app.route("/hr/reports/attendance")
@require_role(*HR_ROLES)
def report_attendance():
    m = month_arg()
    return render_template("report_attendance.html", month=m,
                           rows=query("SELECT * FROM fn_attendance_summary(%s)", (m,)))


@app.route("/hr/reports/late")
@require_role(*HR_ROLES)
def report_late():
    m = month_arg()
    rows = query("SELECT * FROM fn_late_marks_report(%s, (%s::date + interval '1 month - 1 day')::date)", (m, m))
    return render_template("report_late.html", month=m, rows=rows)


@app.route("/hr/audit")
@require_role(*HR_ROLES)
def audit():
    rows = query("SELECT log_id, table_name, action, record_id, db_user, app_user, changed_at "
                 "FROM audit_log ORDER BY log_id DESC LIMIT 100")
    return render_template("audit.html", rows=rows)


# --------------------------------------------------------------------------
# EMPLOYEE (self-service; DB role payroll_employee + RLS)
# --------------------------------------------------------------------------
@app.route("/me")
@require_role("EMPLOYEE", *HR_ROLES)
def my_dashboard():
    if session["user"]["role"] in HR_ROLES:
        return redirect(url_for("hr_dashboard"))
    m = month_arg()
    me = query("""SELECT e.*, d.dept_name, g.title FROM employee e JOIN department d USING (dept_id)
                  JOIN designation g USING (desig_id)""", one=True)          # RLS -> own row only
    summary = query("SELECT * FROM fn_attendance_summary(%s)", (m,), one=True)
    days = query("""SELECT a.*, (a.check_in > e.shift_start + interval '10 minutes') AS late
                    FROM attendance a JOIN employee e USING (emp_id)
                    WHERE att_date BETWEEN %s AND (%s::date + interval '1 month - 1 day') ORDER BY att_date""", (m, m))
    slips = query("SELECT pay_month, pay_period, gross_earnings, net_pay FROM vw_salary_slip ORDER BY pay_month DESC")
    return render_template("my_dashboard.html", me=me, summary=summary, days=days, slips=slips, month=m)


@app.route("/me/leaves", methods=["GET", "POST"])
@require_role("EMPLOYEE")
def my_leaves():
    if request.method == "POST":
        f = request.form
        try:
            with db.transaction(conn()) as cur:
                cur.execute("""INSERT INTO leave_request (emp_id, leave_type_id, start_date, end_date, reason)
                               VALUES (%s,%s,%s,%s,%s)""",
                            (session["user"]["emp_id"], f["leave_type_id"], f["start_date"], f["end_date"], f["reason"]))
            flash("Leave request submitted", "ok")
        except psycopg2.Error as e:
            flash(db.db_error_message(e), "error")
        return redirect(url_for("my_leaves"))
    rows = query("""SELECT l.*, t.code, fn_working_days_between(l.start_date, l.end_date) AS days
                    FROM leave_request l JOIN leave_type t USING (leave_type_id) ORDER BY start_date DESC""")
    return render_template("my_leaves.html", rows=rows, types=query("SELECT * FROM leave_type ORDER BY leave_type_id"))


# --------------------------------------------------------------------------
# shared : salary slip (employee sees only own thanks to RLS -> 404 otherwise)
# --------------------------------------------------------------------------
@app.route("/payslip/<int:emp_id>/<month>")
@require_role("EMPLOYEE", *HR_ROLES)
def payslip(emp_id, month):
    m = month_arg_value(month)
    slip = query("SELECT * FROM fn_salary_slip(%s, %s)", (emp_id, m), one=True)
    if slip is None:
        if session["user"]["role"] == "EMPLOYEE" and emp_id != session["user"]["emp_id"]:
            log.warning("UNAUTHORIZED %s tried payslip of emp %s", session["user"]["username"], emp_id)
        abort(404)
    return render_template("payslip.html", s=slip)


def month_arg_value(raw):
    try:
        y, mth = map(int, raw.split("-")[:2])
        return date(y, mth, 1)
    except ValueError:
        abort(400)


if __name__ == "__main__":
    app.run(debug=os.getenv("FLASK_DEBUG") == "1", port=int(os.getenv("PORT", "5000")))
