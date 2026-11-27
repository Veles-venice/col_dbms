-- =====================================================================
-- PHASE 2 : Realistic sample data
-- 12 employees, 4 departments, attendance for Aug-Oct 2026 (3 months),
-- leave requests, one salary revision and processed payroll.
-- All rows go through the Phase 2 triggers (nothing is bypassed).
-- =====================================================================

INSERT INTO department (dept_name, location) VALUES
 ('Engineering', 'Bengaluru'), ('Human Resources', 'Mumbai'),
 ('Finance', 'Mumbai'),        ('Sales', 'Delhi');

INSERT INTO designation (title, grade) VALUES
 ('Software Engineer','G2'), ('Senior Software Engineer','G3'), ('Engineering Manager','G5'),
 ('HR Executive','G2'),      ('HR Manager','G4'),
 ('Accountant','G2'),        ('Finance Manager','G4'),
 ('Sales Executive','G1'),   ('Sales Manager','G4');

INSERT INTO employee (emp_code, first_name, last_name, email, phone, dept_id, desig_id,
                      manager_id, date_of_joining, shift_start) VALUES
 ('EMP001','Arjun','Mehta',   'arjun.mehta@acme.in',   '9810000001',1,3,NULL,'2019-06-10','09:30'),
 ('EMP002','Priya','Sharma',  'priya.sharma@acme.in',  '9810000002',2,5,NULL,'2020-01-15','09:30'),
 ('EMP003','Rohan','Iyer',    'rohan.iyer@acme.in',    '9810000003',1,2,1,   '2021-03-01','09:30'),
 ('EMP004','Sneha','Patil',   'sneha.patil@acme.in',   '9810000004',1,1,1,   '2023-07-17','10:00'),
 ('EMP005','Karan','Verma',   'karan.verma@acme.in',   '9810000005',1,1,1,   '2024-02-05','10:00'),
 ('EMP006','Ananya','Rao',    'ananya.rao@acme.in',    '9810000006',3,7,NULL,'2018-11-20','09:00'),
 ('EMP007','Vikram','Singh',  'vikram.singh@acme.in',  '9810000007',3,6,6,   '2022-08-01','09:00'),
 ('EMP008','Neha','Kulkarni', 'neha.kulkarni@acme.in', '9810000008',2,4,2,   '2023-01-09','09:30'),
 ('EMP009','Aditya','Nair',   'aditya.nair@acme.in',   '9810000009',4,9,NULL,'2019-09-23','09:00'),
 ('EMP010','Pooja','Gupta',   'pooja.gupta@acme.in',   '9810000010',4,8,9,   '2024-06-03','09:00'),
 ('EMP011','Rahul','Das',     'rahul.das@acme.in',     '9810000011',4,8,9,   '2025-04-14','09:00'),
 ('EMP012','Ishita','Bose',   'ishita.bose@acme.in',   '9810000012',1,1,1,   '2026-09-07','10:00');  -- new joiner

INSERT INTO salary_structure (emp_id, basic, hra, allowances, pf_percent, effective_from) VALUES
 (1, 150000, 60000, 40000, 12, '2026-04-01'),
 (2, 110000, 44000, 26000, 12, '2026-04-01'),
 (3,  90000, 36000, 24000, 12, '2026-04-01'),
 (4,  45000, 18000, 12000, 12, '2026-04-01'),
 (5,  40000, 16000, 10000, 12, '2026-04-01'),
 (6, 120000, 48000, 32000, 12, '2026-04-01'),
 (7,  50000, 20000, 10000, 12, '2026-04-01'),
 (8,  35000, 14000,  8000, 12, '2026-04-01'),
 (9, 100000, 40000, 30000, 12, '2026-04-01'),
 (10, 25000, 10000,  7000, 12, '2026-04-01'),
 (11, 22000,  8800,  6000, 12, '2026-04-01'),
 (12, 42000, 16800, 10000, 12, '2026-09-07');

-- New income-tax regime (sample values; editable without code changes)
INSERT INTO tax_regime (financial_year, std_deduction, rebate_limit, cess_percent)
VALUES ('2026-27', 75000, 1200000, 4);
INSERT INTO tax_slab (regime_id, lower_limit, upper_limit, rate_percent) VALUES
 (1,       0,  400000,  0), (1,  400000,  800000,  5), (1,  800000, 1200000, 10),
 (1, 1200000, 1600000, 15), (1, 1600000, 2000000, 20), (1, 2000000, 2400000, 25),
 (1, 2400000,    NULL, 30);

INSERT INTO holiday VALUES
 ('2026-08-15','Independence Day'), ('2026-08-28','Raksha Bandhan'),
 ('2026-09-14','Ganesh Chaturthi'), ('2026-10-02','Gandhi Jayanti'),
 ('2026-10-20','Dussehra');

INSERT INTO leave_type (code, name, annual_quota, is_paid) VALUES
 ('CL','Casual Leave', 8, TRUE), ('SL','Sick Leave', 8, TRUE),
 ('EL','Earned Leave', 15, TRUE), ('LOP','Loss of Pay', NULL, FALSE);

-- Leave requests (inserted BEFORE attendance so attendance skips leave days)
INSERT INTO leave_request (emp_id, leave_type_id, start_date, end_date, reason, status, applied_on, reviewed_by) VALUES
 (3, 1, '2026-08-10','2026-08-11','Family function',      'APPROVED','2026-08-03',1),
 (4, 2, '2026-08-19','2026-08-20','Fever',                'APPROVED','2026-08-19',1),
 (5, 3, '2026-09-21','2026-09-25','Vacation - Goa',       'APPROVED','2026-09-01',1),
 (7, 1, '2026-09-08','2026-09-08','Personal work',        'APPROVED','2026-09-04',6),
 (8, 2, '2026-10-05','2026-10-06','Viral infection',      'APPROVED','2026-10-05',2),
 (10,4, '2026-10-12','2026-10-16','Extended travel',      'APPROVED','2026-10-01',9),
 (11,1, '2026-08-24','2026-08-24','Bank work',            'APPROVED','2026-08-20',9),
 (9, 3, '2026-10-26','2026-10-30','Annual vacation',      'APPROVED','2026-10-10',NULL),
 (3, 1, '2026-10-22','2026-10-23','Wedding',              'REJECTED','2026-10-15',1),
 (6, 1, '2026-12-14','2026-12-15','Year-end trip',        'PENDING', '2026-11-20',NULL),
 (12,2, '2026-12-02','2026-12-02','Medical appointment',  'PENDING', '2026-11-25',NULL);

-- Attendance: every working day Aug-Oct 2026, deterministic pseudo-random
--   ~4% absent, ~5% half-day, ~15% late arrivals, rest on time.
WITH days AS (
    SELECT d::DATE AS d FROM generate_series('2026-08-01'::DATE, '2026-10-31'::DATE, INTERVAL '1 day') d
), base AS (
    SELECT e.emp_id, e.shift_start, days.d,
           abs(hashtext(e.emp_id || ':' || days.d)) % 100       AS r1,
           abs(hashtext(days.d || '#' || e.emp_id)) % 100       AS r2,
           abs(hashtext('x' || e.emp_id || days.d)) % 60        AS r3
    FROM employee e CROSS JOIN days
    WHERE fn_is_working_day(days.d)
      AND days.d >= e.date_of_joining
      AND NOT EXISTS (SELECT 1 FROM leave_request l
                      WHERE l.emp_id = e.emp_id AND l.status = 'APPROVED'
                        AND days.d BETWEEN l.start_date AND l.end_date)
), shaped AS (
    SELECT emp_id, d,
           CASE WHEN r1 < 4 THEN 'ABSENT' WHEN r1 < 9 THEN 'HALF_DAY' ELSE 'PRESENT' END AS status,
           CASE WHEN r2 < 15 THEN shift_start + make_interval(mins => 11 + r3 % 50)   -- late
                ELSE shift_start + make_interval(mins => (r3 % 25) - 20)             -- -20..+4
           END AS cin, r3
    FROM base
)
INSERT INTO attendance (emp_id, att_date, check_in, check_out, status)
SELECT emp_id, d,
       CASE WHEN status = 'ABSENT' THEN NULL ELSE cin END,
       CASE status WHEN 'ABSENT' THEN NULL
                   WHEN 'HALF_DAY' THEN cin + make_interval(mins => 240 + r3)
                   ELSE cin + make_interval(mins => 510 + r3) END,
       status
FROM shaped
ORDER BY d, emp_id;

-- A salary revision for Karan (EMP005) effective 1 Oct 2026 via the procedure
CALL sp_revise_salary(5, 46000, 18400, 11600, '2026-10-01');

-- Process payroll for the three months (each in its own transaction)
BEGIN; CALL sp_run_monthly_payroll('2026-08-01'); COMMIT;
BEGIN; CALL sp_run_monthly_payroll('2026-09-01'); COMMIT;
BEGIN; CALL sp_run_monthly_payroll('2026-10-01'); COMMIT;

-- Application users. Passwords hashed with bcrypt (pgcrypto).
--   admin / Admin@123      hr.priya / Hr@12345      emp003..emp012 / Emp@123
INSERT INTO app_user (username, password_hash, role, emp_id) VALUES
 ('admin',    crypt('Admin@123', gen_salt('bf', 8)), 'ADMIN', 1),
 ('hr.priya', crypt('Hr@12345',  gen_salt('bf', 8)), 'HR',    2);
INSERT INTO app_user (username, password_hash, role, emp_id)
SELECT lower(emp_code), crypt('Emp@123', gen_salt('bf', 8)), 'EMPLOYEE', emp_id
FROM employee WHERE emp_id > 2;
