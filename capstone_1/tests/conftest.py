"""Test harness: builds a fresh `payroll_test` database from the project's SQL
scripts, provides per-test connections that are ROLLED BACK afterwards, and
writes docs/TEST_RESULTS.md documenting every test case and its result."""
import os
import re
import subprocess
import sys
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
TEST_DB = os.environ.setdefault("PGDATABASE_TEST", "payroll_test")
os.environ["PGDATABASE"] = TEST_DB          # the app + db layer read this
sys.path.insert(0, str(ROOT / "app"))

import db  # noqa: E402

RESULTS = []


def pytest_sessionstart(session):
    subprocess.run([str(ROOT / "setup_db.sh"), TEST_DB], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


@pytest.fixture
def hr():
    c = db.connect("HR", 1, "pytest-hr")
    yield c
    c.rollback()
    c.close()


@pytest.fixture
def emp():
    """Connection as employee EMP004 (Sneha Patil, emp_id=4)."""
    c = db.connect("EMPLOYEE", 4, "emp004")
    yield c
    c.rollback()
    c.close()


@pytest.fixture
def client():
    import app as webapp
    webapp.app.config["TESTING"] = True
    with webapp.app.test_client() as c:
        yield c


@pytest.fixture
def note(request):
    def _note(text):
        request.node.user_properties.append(("actual", str(text)))
    return _note


@pytest.hookimpl(hookwrapper=True)
def pytest_runtest_makereport(item, call):
    outcome = yield
    rep = outcome.get_result()
    if rep.when == "call" or (rep.when == "setup" and rep.failed):
        doc = (item.function.__doc__ or "").strip()
        m = re.match(r"\[(\w+)\]\s*(.*?)\s*Expected:\s*(.*)", doc, re.S)
        cat, desc, exp = (m.groups() if m else ("OTHER", doc, ""))
        actual = "; ".join(v for k, v in item.user_properties if k == "actual")
        if rep.failed:
            actual = (actual + " | " if actual else "") + str(rep.longrepr).splitlines()[-1][:200]
        RESULTS.append(dict(id=item.name, cat=cat, desc=" ".join(desc.split()),
                            exp=" ".join(exp.split()), actual=actual,
                            result="PASS" if rep.passed else "FAIL", ms=rep.duration * 1000))


def pytest_sessionfinish(session, exitstatus):
    if not RESULTS:
        return
    order = ["VALID", "INVALID", "BOUNDARY", "UNAUTHORIZED", "TRANSACTION"]
    RESULTS.sort(key=lambda r: (order.index(r["cat"]) if r["cat"] in order else 99))
    passed = sum(r["result"] == "PASS" for r in RESULTS)
    lines = ["# Phase 4 - Test Results", "",
             f"Run: {time.strftime('%Y-%m-%d %H:%M')}  |  Database: `{TEST_DB}` (rebuilt from scripts)  |  "
             f"**{passed}/{len(RESULTS)} passed**", "",
             "Each test runs in its own transaction which is rolled back afterwards, so tests are independent.", ""]
    for cat in order + ["OTHER"]:
        rows = [r for r in RESULTS if r["cat"] == cat]
        if not rows:
            continue
        lines += [f"## {cat.title()} cases", "",
                  "| # | Test | What is tested | Expected | Actual (observed) | Result |",
                  "|---|------|----------------|----------|-------------------|--------|"]
        for i, r in enumerate(rows, 1):
            esc = lambda s: s.replace("|", "\\|")
            lines.append(f"| {cat[0]}{i} | `{r['id']}` | {esc(r['desc'])} | {esc(r['exp'])} | "
                         f"{esc(r['actual'])} | {'✅' if r['result'] == 'PASS' else '❌'} {r['result']} |")
        lines.append("")
    (ROOT / "docs").mkdir(exist_ok=True)
    (ROOT / "docs" / "TEST_RESULTS.md").write_text("\n".join(lines), encoding="utf-8")
