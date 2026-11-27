"""Database access layer.

Every request opens a connection as the PostgreSQL role that matches the
logged-in user's application role, so access control is enforced by the
database (GRANTs + Row-Level Security), not only by the Python code.
"""
import os
from contextlib import contextmanager

import psycopg2
import psycopg2.extras

DB_SETTINGS = dict(
    host=os.getenv("PGHOST", "localhost"),
    port=int(os.getenv("PGPORT", "5432")),
    dbname=os.getenv("PGDATABASE", "payroll_db"),
)

ROLE_LOGINS = {
    "AUTH":     ("payroll_auth",     os.getenv("AUTH_DB_PASS", "auth_db_pass")),
    "ADMIN":    ("payroll_hr",       os.getenv("HR_DB_PASS", "hr_db_pass")),
    "HR":       ("payroll_hr",       os.getenv("HR_DB_PASS", "hr_db_pass")),
    "EMPLOYEE": ("payroll_employee", os.getenv("EMP_DB_PASS", "emp_db_pass")),
}


def connect(app_role, emp_id=None, username=None):
    """Open a connection as the DB role mapped to `app_role` and tag the session."""
    user, password = ROLE_LOGINS[app_role]
    conn = psycopg2.connect(user=user, password=password,
                            cursor_factory=psycopg2.extras.RealDictCursor, **DB_SETTINGS)
    with conn.cursor() as cur:
        cur.execute("SELECT set_config('app.emp_id', %s, false), set_config('app.username', %s, false)",
                    ("" if emp_id is None else str(emp_id), username or ""))
    conn.commit()
    return conn


@contextmanager
def transaction(conn, isolation=None):
    """BEGIN ... COMMIT on success, ROLLBACK on any exception (then re-raise)."""
    try:
        with conn.cursor() as cur:
            if isolation:
                cur.execute(f"SET TRANSACTION ISOLATION LEVEL {isolation}")
            yield cur
        conn.commit()
    except Exception:
        conn.rollback()
        raise


def authenticate(username, password):
    conn = connect("AUTH")
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT * FROM fn_authenticate(%s, %s)", (username, password))
            return cur.fetchone()
    finally:
        conn.close()


def db_error_message(exc):
    """Human-readable message from a PostgreSQL error (trigger/constraint)."""
    diag = getattr(exc, "diag", None)
    if diag is not None and diag.message_primary:
        return diag.message_primary
    return str(exc).splitlines()[0]
