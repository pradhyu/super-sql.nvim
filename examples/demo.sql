-- =============================================================================
-- super-sql.nvim Interactive Example Worksheet
-- =============================================================================
-- Quick Keys:
--   <leader>Q?  Snacks Action Hub        <leader>Qi  Toggle Snappy SQL IDE
--   <leader>Qa  Pick / Attach DB         <leader>Qo  Toggle Schema Explorer
--   <leader>Qt  Pick Table (preview)     <leader>Qk  Multi-Select Columns (<Tab>)
--   <leader>Qr  Run Statement at Cursor  <leader>Qe  Explain Plan (P=pin, D=diff)
--   <leader>Qh  Search SQL History       <leader>Qd  Open Grid in super-datatables
--   <leader>QI  Send SQL + Error + DDL + Plan to super-harness.nvim
--
-- Grid Keys:
--   K  Vertical Record Card    m / =  Two-Row Vertical Diff    A  Aggregates
--   Y  Yank with Headers       ]p     Fetch Next Page          gD DataTables
-- =============================================================================

-- 1. Basic Query + FK Join (place cursor here and press <leader>Qr to run,
--    or press <leader>Qk to multi-select columns from e / d!)
SELECT
    e.employee_id,
    e.first_name || ' ' || e.last_name AS full_name,
    d.department_name,
    e.job_title,
    e.salary,
    e.metadata
FROM dev_user.employees e
JOIN dev_user.departments d ON d.department_id = e.department_id
ORDER BY e.salary DESC;

-- 2. Bind Variables + Magic SQL Developer Comment Hint (/*csv*/, /*json*/, /*insert*/, /*markdown*/)
SELECT /*csv*/
    o.order_id,
    c.company_name,
    c.tier,
    o.order_status,
    o.order_total
FROM dev_user.orders o
JOIN dev_user.customers c ON c.customer_id = o.customer_id
WHERE o.order_total >= :min_total
ORDER BY o.order_total DESC;

-- 3. Oracle 23ai Native JSON Query
SELECT
    e.employee_id,
    e.first_name,
    JSON_VALUE(e.metadata, '$.level')  AS eng_level,
    JSON_VALUE(e.metadata, '$.remote') AS is_remote
FROM dev_user.employees e
WHERE JSON_VALUE(e.metadata, '$.level') IN ('L7', 'L8');

-- 4. PL/SQL Block with DBMS_OUTPUT & SYS_REFCURSOR
DECLARE
    v_total NUMBER;
BEGIN
    v_total := dev_user.order_pkg.get_customer_total(1);
    DBMS_OUTPUT.PUT_LINE('Customer #1 total = $' || TO_CHAR(v_total, '999,999.00'));
END;
/

-- 5. Explain Plan Test (press <leader>Qe, then P to pin, edit query, <leader>Qe, D to diff!)
SELECT
    d.department_name,
    COUNT(e.employee_id) AS headcount,
    ROUND(AVG(e.salary), 2) AS avg_salary
FROM dev_user.departments d
LEFT JOIN dev_user.employees e ON e.department_id = d.department_id
GROUP BY d.department_name;

-- 6. PROD Safety Shield Test (triggers confirmation warning for unbounded DELETE!)
-- DELETE FROM dev_user.employees;
