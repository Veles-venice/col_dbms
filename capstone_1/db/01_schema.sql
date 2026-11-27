-- =====================================================================
-- PHASE 1 : Data Modeling & Schema Design
-- Payroll & Attendance Management System  (PostgreSQL 14+)
-- This schema is the single source of truth and is used UNCHANGED by
-- Phases 2-5. Later phases only ADD functions, triggers, indexes,
-- views and grants on top of it.
-- =====================================================================

DROP SCHEMA IF EXISTS public CASCADE;
CREATE SCHEMA public;
CREATE EXTENSION IF NOT EXISTS pgcrypto;   -- password hashing for app_user

-- ---------------------------------------------------------------------
-- Lookup / master tables
-- ---------------------------------------------------------------------
CREATE TABLE department (
    dept_id      SERIAL       PRIMARY KEY,
    dept_name    VARCHAR(60)  NOT NULL UNIQUE,
    location     VARCHAR(60)  NOT NULL
);

CREATE TABLE designation (
    desig_id     SERIAL       PRIMARY KEY,
    title        VARCHAR(60)  NOT NULL UNIQUE,
    grade        CHAR(2)      NOT NULL             -- e.g. G1..G6
);

CREATE TABLE employee (
    emp_id          SERIAL        PRIMARY KEY,
    emp_code        VARCHAR(10)   NOT NULL UNIQUE,          -- e.g. EMP001
    first_name      VARCHAR(40)   NOT NULL,
    last_name       VARCHAR(40)   NOT NULL,
    email           VARCHAR(100)  NOT NULL UNIQUE,
    phone           VARCHAR(15),
    dept_id         INT           NOT NULL REFERENCES department(dept_id),
    desig_id        INT           NOT NULL REFERENCES designation(desig_id),
    manager_id      INT           REFERENCES employee(emp_id),   -- self-reference
    date_of_joining DATE          NOT NULL,
    shift_start     TIME          NOT NULL DEFAULT '09:30',
    status          VARCHAR(10)   NOT NULL DEFAULT 'ACTIVE'
                    CHECK (status IN ('ACTIVE','INACTIVE')),
    CHECK (manager_id IS NULL OR manager_id <> emp_id)
);

-- ---------------------------------------------------------------------
-- Salary : versioned salary structure (one row per revision)
-- ---------------------------------------------------------------------
CREATE TABLE salary_structure (
    salary_id       SERIAL         PRIMARY KEY,
    emp_id          INT            NOT NULL REFERENCES employee(emp_id),
    basic           NUMERIC(12,2)  NOT NULL CHECK (basic > 0),
    hra             NUMERIC(12,2)  NOT NULL DEFAULT 0 CHECK (hra >= 0),
    allowances      NUMERIC(12,2)  NOT NULL DEFAULT 0 CHECK (allowances >= 0),
    pf_percent      NUMERIC(5,2)   NOT NULL DEFAULT 12.00
                    CHECK (pf_percent BETWEEN 0 AND 100),
    effective_from  DATE           NOT NULL,
    effective_to    DATE,                                        -- NULL = current
    UNIQUE (emp_id, effective_from),
    CHECK (effective_to IS NULL OR effective_to >= effective_from)
);

-- ---------------------------------------------------------------------
-- Tax configuration (regime header + slabs)
-- ---------------------------------------------------------------------
CREATE TABLE tax_regime (
    regime_id       SERIAL         PRIMARY KEY,
    financial_year  VARCHAR(9)     NOT NULL UNIQUE,              -- '2026-27'
    std_deduction   NUMERIC(12,2)  NOT NULL CHECK (std_deduction >= 0),
    rebate_limit    NUMERIC(12,2)  NOT NULL CHECK (rebate_limit >= 0),
    cess_percent    NUMERIC(5,2)   NOT NULL CHECK (cess_percent >= 0)
);

CREATE TABLE tax_slab (
    slab_id      SERIAL         PRIMARY KEY,
    regime_id    INT            NOT NULL REFERENCES tax_regime(regime_id),
    lower_limit  NUMERIC(12,2)  NOT NULL CHECK (lower_limit >= 0),
    upper_limit  NUMERIC(12,2),                                  -- NULL = no cap
    rate_percent NUMERIC(5,2)   NOT NULL CHECK (rate_percent BETWEEN 0 AND 100),
    UNIQUE (regime_id, lower_limit),
    CHECK (upper_limit IS NULL OR upper_limit > lower_limit)
);

-- ---------------------------------------------------------------------
-- Attendance
-- ---------------------------------------------------------------------
CREATE TABLE holiday (
    holiday_date DATE         PRIMARY KEY,
    name         VARCHAR(60)  NOT NULL
);

CREATE TABLE attendance (
    att_id     BIGSERIAL    PRIMARY KEY,
    emp_id     INT          NOT NULL REFERENCES employee(emp_id),
    att_date   DATE         NOT NULL,
    check_in   TIME,
    check_out  TIME,
    status     VARCHAR(10)  NOT NULL
               CHECK (status IN ('PRESENT','HALF_DAY','ABSENT')),
    UNIQUE (emp_id, att_date),                       -- one entry per day
    CHECK (status = 'ABSENT' OR check_in IS NOT NULL),
    CHECK (check_out IS NULL OR check_in IS NULL OR check_out > check_in)
);

-- ---------------------------------------------------------------------
-- Leave
-- ---------------------------------------------------------------------
CREATE TABLE leave_type (
    leave_type_id  SERIAL       PRIMARY KEY,
    code           VARCHAR(5)   NOT NULL UNIQUE,     -- CL, SL, EL, LOP
    name           VARCHAR(40)  NOT NULL,
    annual_quota   INT          CHECK (annual_quota IS NULL OR annual_quota >= 0),
    is_paid        BOOLEAN      NOT NULL
);

CREATE TABLE leave_request (
    leave_id       SERIAL       PRIMARY KEY,
    emp_id         INT          NOT NULL REFERENCES employee(emp_id),
    leave_type_id  INT          NOT NULL REFERENCES leave_type(leave_type_id),
    start_date     DATE         NOT NULL,
    end_date       DATE         NOT NULL,
    reason         VARCHAR(200),
    status         VARCHAR(10)  NOT NULL DEFAULT 'PENDING'
                   CHECK (status IN ('PENDING','APPROVED','REJECTED','CANCELLED')),
    applied_on     TIMESTAMP    NOT NULL DEFAULT now(),
    reviewed_by    INT          REFERENCES employee(emp_id),
    CHECK (end_date >= start_date)
);

-- ---------------------------------------------------------------------
-- Payroll : one processed pay record per employee per month
-- ---------------------------------------------------------------------
CREATE TABLE payroll (
    payroll_id       SERIAL         PRIMARY KEY,
    emp_id           INT            NOT NULL REFERENCES employee(emp_id),
    salary_id        INT            NOT NULL REFERENCES salary_structure(salary_id),
    pay_month        DATE           NOT NULL CHECK (EXTRACT(DAY FROM pay_month) = 1),
    working_days     NUMERIC(4,1)   NOT NULL CHECK (working_days >= 0),
    present_days     NUMERIC(4,1)   NOT NULL CHECK (present_days >= 0),
    paid_leave_days  NUMERIC(4,1)   NOT NULL CHECK (paid_leave_days >= 0),
    lop_days         NUMERIC(4,1)   NOT NULL CHECK (lop_days >= 0),
    gross_earnings   NUMERIC(12,2)  NOT NULL CHECK (gross_earnings >= 0),
    pf_deduction     NUMERIC(12,2)  NOT NULL CHECK (pf_deduction >= 0),
    tax_deduction    NUMERIC(12,2)  NOT NULL CHECK (tax_deduction >= 0),
    net_pay          NUMERIC(12,2)  NOT NULL CHECK (net_pay >= 0),
    generated_at     TIMESTAMP      NOT NULL DEFAULT now(),
    UNIQUE (emp_id, pay_month)
);

-- ---------------------------------------------------------------------
-- Application users (for the Phase 5 UI) and audit trail
-- ---------------------------------------------------------------------
CREATE TABLE app_user (
    user_id        SERIAL        PRIMARY KEY,
    username       VARCHAR(40)   NOT NULL UNIQUE,
    password_hash  VARCHAR(256)  NOT NULL,
    role           VARCHAR(10)   NOT NULL CHECK (role IN ('ADMIN','HR','EMPLOYEE')),
    emp_id         INT           UNIQUE REFERENCES employee(emp_id),
    CHECK (role <> 'EMPLOYEE' OR emp_id IS NOT NULL)
);

CREATE TABLE audit_log (
    log_id      BIGSERIAL    PRIMARY KEY,
    table_name  VARCHAR(40)  NOT NULL,
    action      VARCHAR(10)  NOT NULL,
    record_id   INT,
    db_user     VARCHAR(60)  NOT NULL DEFAULT current_user,
    app_user    VARCHAR(60),
    changed_at  TIMESTAMP    NOT NULL DEFAULT now(),
    old_data    JSONB,
    new_data    JSONB
);
