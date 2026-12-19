-- =============================================================================
-- super-sql.nvim Interactive Example Worksheet (Zero-Shift <leader>o* keys!)
-- =============================================================================
-- Run Query Under Cursor (ends with `;` or `/`):
--   Click ▶ in left gutter  |  <C-CR> (SQL Developer!)  |  <leader>or
--   Jump between queries:   ]q / [q
--
-- Quick Keys (all lowercase, zero Shift):
--   <leader>om  Snacks Action Menu       <leader>oi  Toggle Snappy SQL IDE
--   <leader>oa  Pick / Attach DB         <leader>oo  Toggle Schema Explorer
--   <leader>ot  Pick Table (preview)     <leader>ok  Multi-Select Columns (<Tab>)
--   <leader>or  Run Statement at Cursor  <leader>os  Run Full Script
--   <leader>oe  Explain Plan (P/D diff)  <leader>oh  Search SQL History
SELECT
    employee_id,
    department_id,
    first_name,
    last_name,
    job_title,
    salary,
    metadata
FROM dev_user.employees
FETCH FIRST 50 ROWS ONLY;
--   <leader>oc  COMMIT                   <leader>ob  ROLLBACK
--   <leader>od  Open in super-datatables <leader>op  Push context to super-harness
--
-- DataTable Grid Keys (`?` for full cheatsheet):
--   gA / gB  ASCII ↔ UI Borders   gr / gz / gm  Rainbow / Zebra / Heatmap
--   s / S    Sort ▲ / ▼ (or click header!)      f / fv / fx / /  Filterlso 
--   K        Record Card / JSON   m / =  Row Diff    A  Aggregates   gt Export
-- =============================================================================

-- 1. Basic Query + FK Join (click ▶ on SELECT line, or press <C-CR> / <leader>or!)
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
