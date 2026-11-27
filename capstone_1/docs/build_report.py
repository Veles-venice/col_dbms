"""Builds docs/Project_Report.pdf from live database output + project files.
Usage:  PGHOST=... PGDATABASE=payroll_db python docs/build_report.py
Needs Chrome/Chromium + playwright for HTML -> PDF."""
import base64
import html
import os
import re
from pathlib import Path

import psycopg2
import psycopg2.extras

ROOT = Path(__file__).resolve().parents[1]
DOCS = ROOT / "docs"
conn = psycopg2.connect(dbname=os.getenv("PGDATABASE", "payroll_db"), user=os.getenv("PGUSER", "postgres"),
                        host=os.getenv("PGHOST", "localhost"), cursor_factory=psycopg2.extras.RealDictCursor)


def q(sql):
    with conn.cursor() as c:
        c.execute(sql)
        return c.fetchall()


def img(path, width="100%"):
    data = base64.b64encode((DOCS / path).read_bytes()).decode()
    return f'<img src="data:image/png;base64,{data}" style="width:{width}">'


def table(rows, cols=None, num=()):
    if not rows:
        return "<p>(no rows)</p>"
    cols = cols or list(rows[0].keys())
    h = "".join(f'<th class="{"n" if c in num else ""}">{html.escape(c)}</th>' for c in cols)
    b = "".join("<tr>" + "".join(f'<td class="{"n" if c in num else ""}">{html.escape(fmt(r[c]))}</td>' for c in cols) + "</tr>" for r in rows)
    return f"<table><thead><tr>{h}</tr></thead><tbody>{b}</tbody></table>"


def fmt(v):
    if v is None:
        return "—"
    if hasattr(v, "strftime") and hasattr(v, "hour") and not hasattr(v, "day"):
        return v.strftime("%H:%M")
    return str(v)


def code(text):
    return f"<pre>{html.escape(text.strip())}</pre>"


def sql_block(file, start, end=None):
    s = (ROOT / file).read_text()
    i = s.index(start)
    j = s.index(end, i) if end else len(s)
    return code(s[i:j])


# --------------------------------------------------------------------- data
summary = q("SELECT emp_code, employee_name, department, working_days wd, present, half_day, absent, paid_leave, "
            "unpaid_leave, late_marks, attendance_pct FROM fn_attendance_summary('2026-10-01')")
register = q("SELECT emp_code, employee_name, working_days wd, present_days present, paid_leave_days pl, lop_days lop, "
             "gross_earnings gross, pf_deduction pf, tax_deduction tds, net_pay net FROM vw_salary_slip "
             "WHERE pay_month='2026-10-01' ORDER BY emp_code")
late = q("SELECT emp_code, employee_name, shift_start, late_days, avg_minutes_late, max_minutes_late, late_dates "
         "FROM fn_late_marks_report('2026-10-01','2026-10-31')")
slip = q("SELECT * FROM fn_salary_slip(3,'2026-10-01')")[0]
counts = q("""SELECT (SELECT COUNT(*) FROM employee) emp, (SELECT COUNT(*) FROM attendance) att,
                     (SELECT COUNT(*) FROM leave_request) lv, (SELECT COUNT(*) FROM payroll) pay,
                     (SELECT COUNT(*) FROM salary_structure) sal, (SELECT COUNT(*) FROM audit_log) aud""")[0]
explain = (DOCS / "explain_before_after.txt").read_text()
bench = explain[explain.index("############## SUMMARY"):].split("\n", 1)[1].strip()


def plan_excerpt(section_marker, query_marker):
    s = explain[explain.index(section_marker):]
    s = s[s.index(query_marker):]
    lines = s.splitlines()[3:]
    out = []
    for ln in lines:
        if ln.startswith("(") and "rows)" in ln:
            break
        out.append(ln[:118])
    return "\n".join(out)


tests_md = (DOCS / "TEST_RESULTS.md").read_text()
test_rows = []
for ln in tests_md.splitlines():
    m = re.match(r"\| (\w\d+) \| `(\w+)` \| (.*?) \| (.*?) \| (.*?) \| (.*?) \|$", ln)
    if m:
        test_rows.append(dict(zip(["#", "test", "what", "expected", "actual", "result"], m.groups())))
passed = sum("PASS" in r["result"] for r in test_rows)
cat_names = {"V": "Valid", "I": "Invalid", "B": "Boundary", "U": "Unauthorized", "T": "Transaction"}
tx_demo = (DOCS / "outputs" / "transactions_demo.txt").read_text()
_s3 = tx_demo[tx_demo.index('== Scenario 3'):tx_demo.index('== Scenario 4')]
tx_excerpt = (_s3[:_s3.index('CONTEXT')] + '   ... (stack trace omitted) ...' + chr(10)
              + _s3[_s3.index(chr(10) + 'ROLLBACK' + chr(10)) + 1:])



test_html = table([{"#": r["#"], "Category": cat_names.get(r["#"][0], ""), "Test case": r["what"], "Expected": r["expected"],
                     "Result": "PASS" if "PASS" in r["result"] else "FAIL"} for r in test_rows])
shots = [("02_hr_dashboard", "HR dashboard"), ("06_payroll_oct", "Payroll run / register"),
         ("09_payslip_emp003", "Salary slip"), ("08_report_late_marks", "Late-marks report"),
         ("11_trigger_duplicate_rejected", "Trigger error shown in UI"), ("13_employee_dashboard", "Employee self-service (own data only)")]
shots_html = "".join(f'<div>{img("screenshots/" + f + ".png", "100%")}<div class="cap">Fig. {i}: {c}</div></div>' for i, (f, c) in enumerate(shots, 2))

CSS = """
@page{size:A4}
body{font-family:'Segoe UI',Roboto,Helvetica,Arial,sans-serif;font-size:9.6pt;line-height:1.38;color:#1d2433}
h1{font-size:18pt;color:#1f5fbf;margin:0}h2{font-size:12.5pt;color:#1f5fbf;border-bottom:1.5px solid #1f5fbf;padding-bottom:2pt;margin:12pt 0 5pt}
h2,h3{page-break-after:avoid}
h3{font-size:10.2pt;margin:8pt 0 3pt}p{margin:3pt 0 5pt}
table{border-collapse:collapse;width:100%;margin:4pt 0 7pt;font-size:7.9pt}tr{page-break-inside:avoid}
th,td{border:1px solid #d0d5dd;padding:1.5pt 4pt;text-align:left;vertical-align:top}th{background:#eef4ff}td.n,th.n{text-align:right}
pre{background:#f6f7f9;border:1px solid #e4e7ec;padding:4pt;font-size:7.4pt;line-height:1.3;white-space:pre-wrap;margin:3pt 0 6pt}
.head{display:flex;justify-content:space-between;align-items:flex-end;border-bottom:2px solid #1f5fbf;padding-bottom:5pt;margin-bottom:6pt}
.head .sub{color:#475467;font-size:10pt}.meta{white-space:nowrap;flex-shrink:0;margin-left:12pt;font-size:8.6pt;color:#344054;text-align:right;line-height:1.6}
.fig{text-align:center;margin:4pt 0 6pt;page-break-inside:avoid}.cap{font-size:7.8pt;color:#667085;margin-top:1pt}
.fig img,.grid img{border:1px solid #e4e7ec}
.grid img{height:120pt;object-fit:cover;object-position:top left}
.grid{display:grid;grid-template-columns:1fr 1fr;gap:6pt 10pt;margin:4pt 0}.grid div{page-break-inside:avoid;text-align:center}
.kpi{display:flex;gap:6pt;margin:5pt 0}.kpi div{flex:1;border:1px solid #d0d5dd;border-radius:5px;padding:3pt;text-align:center;font-size:8.4pt}
.kpi b{display:block;font-size:13pt;color:#1f5fbf}
.two{display:grid;grid-template-columns:1fr 1fr;gap:10pt}
ul{margin:2pt 0 5pt 14pt;padding:0}li{margin:1pt 0}.small{font-size:8.2pt;color:#475467}
"""

H = []
H.append(f"""<div class="head"><div><h1>PayTrack: Payroll &amp; Attendance Management System</h1>
<div class="sub">DBMS project · 5 phases on a single relational schema · PostgreSQL 16 + Python/Flask</div></div>
<div class="meta">Submitted by: <b>Snehanshu Shekhar</b><br>Roll No.: <b>2501010085</b></div></div>
<div class="kpi"><div><b>{counts['emp']}</b>employees</div><div><b>{counts['att']}</b>attendance rows (Aug-Oct 2026)</div>
<div><b>{counts['lv']}</b>leave requests</div><div><b>{counts['pay']}</b>payroll records</div><div><b>{passed}/{len(test_rows)}</b>tests passed</div></div>
<p>PayTrack manages employees, attendance, leave, versioned salaries and monthly payroll (PF + income-tax TDS) with HR reports.
Phase 1's schema is used <b>unchanged</b> through Phase 5. Later phases only add routines, triggers, indexes, grants and the UI.
The result is one connected app: the web UI calls the same procedures, views and report functions written and tested in Phases 2-4.</p>

<h2>1. Phase 1: Data Modeling &amp; Schema Design</h2>
<div class="fig">{img('diagrams/er_diagram.png', '70%')}<div class="cap">Figure 1: ER diagram (crow's-foot; blue = core entities: Employee, Attendance, Leave, Salary, Payroll)</div></div>
<div class="two"><div>
<table><tr><th>Relationship</th><th>Card.</th><th>Enforced by</th></tr>
<tr><td>Department / Designation → Employee</td><td>1:N</td><td>FK NOT NULL</td></tr>
<tr><td>Employee manages Employee</td><td>1:N opt.</td><td>self FK, CHECK ≠ self</td></tr>
<tr><td>Employee → Attendance</td><td>1:N, 1/day</td><td>UNIQUE(emp_id, att_date)</td></tr>
<tr><td>Employee → Leave request (applies / reviews)</td><td>1:N</td><td>emp_id, reviewed_by FK</td></tr>
<tr><td>Leave type → Leave request</td><td>1:N</td><td>FK</td></tr>
<tr><td>Employee → Salary structure</td><td>1:N versions</td><td>UNIQUE + no-overlap trigger</td></tr>
<tr><td>Employee → Payroll</td><td>1:N, 1/month</td><td>UNIQUE(emp_id, pay_month)</td></tr>
<tr><td>Salary structure → Payroll</td><td>1:N</td><td>payroll.salary_id FK</td></tr>
<tr><td>Tax regime → Tax slab</td><td>1:N</td><td>FK</td></tr></table></div><div>
<p><b>1NF:</b> repeating daily punches, leaves and tax rates from a "monthly sheet" are split into attendance, leave_request and tax_slab.
<b>2NF:</b> name and department depend on emp_id alone, so they move to employee; salary parts depend on the employee and the effective date, so they move to salary_structure.
<b>3NF/BCNF:</b> transitive dependencies are removed into department, designation, leave_type and tax_regime. Every determinant is a key.</p>
<p><b>Controlled redundancy:</b> payroll stores computed amounts as a pay snapshot. Only sp_generate_payroll writes it, and attendance is locked once a month is paid.</p>
<p><b>Fit for payroll:</b> versioned salaries keep old slips reproducible; tax slabs, holidays and quotas are data, not code; per-employee shift_start drives late marks;
CHECK constraints forbid negative pay and invalid statuses.</p></div></div>

<h2>2. Phase 2: Procedural Implementation</h2>
<div class="two"><div>
<table><tr><th>Routine</th><th>Purpose</th></tr>
<tr><td>fn_working_days_between</td><td>Mon-Fri minus holidays</td></tr>
<tr><td>fn_annual_tax(gross, fy)</td><td>slab tax from tax_slab, std deduction, rebate, cess</td></tr>
<tr><td>fn_calculate_salary(emp, m)</td><td>days, gross, PF, TDS, net (pure)</td></tr>
<tr><td>sp_generate_payroll(emp, m)</td><td>upsert one payslip</td></tr>
<tr><td>sp_run_monthly_payroll(m)</td><td>all employees, all-or-nothing</td></tr>
<tr><td>sp_revise_salary(...)</td><td>FOR UPDATE, close old version, open new</td></tr></table></div><div>
<table><tr><th>Trigger</th><th>Rejects</th></tr>
<tr><td>trg_validate_attendance</td><td>future / pre-joining / duplicate dates, out ≤ in, PRESENT on approved leave, month already paid</td></tr>
<tr><td>trg_validate_leave</td><td><b>overlapping</b> pending/approved leave, quota exceeded, end &lt; start, leave on days already marked present</td></tr>
<tr><td>trg_validate_salary</td><td>overlapping salary versions</td></tr>
<tr><td>trg_audit_*</td><td>(logs old/new JSON + user to audit_log)</td></tr></table></div></div>
<pre>payable = present + 0.5·half_days + approved PAID leave (≤ days after joining)     LOP = eligible − payable
gross = monthly CTC × payable / month working days      PF = 12% of earned basic
TDS = slab tax(12·CTC − 75,000; zero if ≤ 12 L; +4% cess) / 12, capped so net ≥ 0      net = gross − PF − TDS</pre>
<p><b>Check (EMP003, Oct 2026):</b> CTC ₹1,50,000, 19.5/20 days, so gross ₹{slip['gross_earnings']:,}; PF ₹{slip['pf_deduction']:,};
tax on 17,25,000 = 1,45,000, plus 4% cess = 1,50,800, so TDS ₹{slip['tax_deduction']:,}; net <b>₹{slip['net_pay']:,}</b>. This matches the DB, and test V2 verifies it independently.
<b>Data:</b> {counts['emp']} employees (4 departments, one mid-month joiner), {counts['att']} attendance rows (~4% absent, 5% half-day, 15% late),
5 holidays, {counts['lv']} leave requests, 1 salary revision and {counts['pay']} payslips. Everything was inserted <i>through</i> the triggers.</p>

<h2>3. Phase 3: Query &amp; Report Development</h2>
<h3>R1: Monthly attendance summary (Oct 2026)</h3>
{table(summary, ['emp_code','employee_name','department','wd','present','half_day','absent','paid_leave','unpaid_leave','late_marks','attendance_pct'], num=('wd','present','half_day','absent','paid_leave','unpaid_leave','late_marks','attendance_pct'))}
<div class="two"><div><h3>R2: Salary slips / payroll register (Oct 2026)</h3>
{table(register, ['emp_code','lop','gross','pf','tds','net'], num=('lop','gross','pf','tds','net'))}</div><div>
<h3>R3: Late-marks report (&gt;10 min after shift)</h3>
{table(late, ['emp_code','late_days','avg_minutes_late','max_minutes_late'], num=('late_days','avg_minutes_late','max_minutes_late'))}</div></div>
<h3>Indexing and execution plans</h3>
<p>R1 and R3 filter by a <b>date range across all employees</b>, which the Phase 1 index (emp_id, att_date) cannot serve, so the planner does a full table scan.
Added: covering index <code>attendance(att_date) INCLUDE (emp_id, status, check_in)</code>, a partial leave index for the overlap trigger, and FK indexes.
Measured with EXPLAIN (ANALYZE, BUFFERS) on the same schema loaded with 2,000 employees × 1 year (520,000 rows):</p>
<table><tr><th>R3 late-marks / R1 summary, Oct 2026</th><th>Before</th><th>After</th></tr>
<tr><td>Access path</td><td>Parallel Seq Scan (removes ~476k rows)</td><td>Index Only Scan, 0 heap fetches</td></tr>
<tr><td>Buffers read on attendance</td><td>4,373 pages</td><td>~220 pages (≈20× less I/O)</td></tr></table>
{code(bench)}

<h2>4. Phase 4: Security, Access Control &amp; Testing</h2>
<p>The app connects as the <b>PostgreSQL role matching the user's role</b>, and Row-Level Security (<code>emp_id = fn_current_emp()</code>) filters
every query for employees. A buggy route still cannot leak or change data. Passwords are bcrypt hashes behind a SECURITY DEFINER login function.</p>
<table><tr><th>Object</th><th>payroll_hr (HR/Admin)</th><th>payroll_employee</th></tr>
<tr><td>employee, attendance, payroll, salary</td><td>full DML</td><td>SELECT own rows only (RLS)</td></tr>
<tr><td>leave_request</td><td>full</td><td>SELECT own; INSERT own (status column not grantable, so PENDING)</td></tr>
<tr><td>payroll procedures</td><td>EXECUTE</td><td>denied</td></tr>
<tr><td>app_user / audit_log</td><td>full / read-only (append-only)</td><td>denied / denied</td></tr></table>
<p><b>Transactions:</b> salary revision (close + open), the monthly payroll run (REPEATABLE READ; one failure rolls back <i>all</i> employees)
and new employee + salary + login each commit as one unit. <code>db.transaction()</code> issues COMMIT on success and ROLLBACK on any error;
sp_revise_salary locks with FOR UPDATE. Demo script: db/08_transactions_demo.sql.</p>
<h3>Test results: {passed}/{len(test_rows)} passed (pytest; fresh DB, each test rolled back; full log in docs/TEST_RESULTS.md)</h3>
{test_html}

<h2>5. Phase 5: Integration &amp; UI</h2>
<p>The Flask UI has no business logic of its own. HR/Admin can manage employees, attendance, leave approval, salary revision,
payroll runs, reports and the audit trail. Employees see only their own attendance and payslips, and can apply for leave. Validation messages come straight from the triggers.</p>
<div class="grid">{shots_html}</div>

<h2>6. Real-World Use &amp; Scaling</h2>
<div class="two"><div><p><b>Use cases:</b> SMEs replacing spreadsheet payroll; shift-based workplaces (factories, BPOs, retail) needing late-mark discipline;
audit and compliance (who changed a salary, and when); employee self-service that cuts HR queries; department payroll budgeting.</p>
<p><b>Limitations:</b> simplified tax (no surcharge, professional tax or ESI); the employee role relies on the app setting app.emp_id; no leave carry-forward.</p></div><div>
<p><b>Scaling to 10k-100k staff:</b> partition attendance by month; run payroll in parallel department batches with set-based SQL;
use read replicas and materialized monthly summaries; add a company/entity table for multi-entity and multi-country tax; SSO and per-user DB roles;
ingest biometric/mobile punches; export bank files and statutory reports (PF, Form 24Q).</p></div></div>
<p><b>Conclusion:</b> five phases on one unchanged schema, with integrity, access control and transactional safety enforced by the database itself
and confirmed by {len(test_rows)} automated tests.</p>""")

doc = f"<!doctype html><html><head><meta charset='utf-8'><style>{CSS}</style></head><body>{''.join(H)}</body></html>"
out_html = DOCS / "Project_Report.html"
out_html.write_text(doc, encoding="utf-8")

from playwright.sync_api import sync_playwright  # noqa: E402

with sync_playwright() as p:
    exe = os.getenv("CHROME_PATH", "/usr/bin/google-chrome")
    br = p.chromium.launch(executable_path=exe if Path(exe).exists() else None, args=["--no-sandbox"])
    pg = br.new_page()
    pg.goto(out_html.as_uri())
    pg.pdf(path=str(DOCS / "Project_Report.pdf"), format="A4", print_background=True,
           display_header_footer=True, header_template="<span></span>",
           footer_template="<div style='font-size:8px;width:100%;text-align:center;color:#888'>PayTrack - Payroll &amp; Attendance DBMS · page <span class='pageNumber'></span> / <span class='totalPages'></span></div>",
           margin={"top": "10mm", "bottom": "12mm", "left": "11mm", "right": "11mm"})
    br.close()
out_html.unlink()
print("written", DOCS / "Project_Report.pdf")
