-- Seed schema for super-sql.nvim local MySQL 8.4 testing
-- Connection: dev_user / DevPass123! @ localhost:3306/devdb

CREATE TABLE departments (
    department_id   INT AUTO_INCREMENT PRIMARY KEY,
    department_name VARCHAR(80)    NOT NULL UNIQUE,
    location        VARCHAR(80)    DEFAULT 'HQ',
    budget          DECIMAL(14, 2) DEFAULT 0 COMMENT 'Annual allocated department budget in USD',
    created_at      TIMESTAMP      DEFAULT CURRENT_TIMESTAMP NOT NULL
) COMMENT='Company departments used to test FK joins, ERDs, and column pickers';

CREATE TABLE employees (
    employee_id   INT AUTO_INCREMENT PRIMARY KEY,
    department_id INT,
    manager_id    INT,
    first_name    VARCHAR(50)    NOT NULL,
    last_name     VARCHAR(50)    NOT NULL,
    email         VARCHAR(120)   NOT NULL UNIQUE,
    job_title     VARCHAR(80)    NOT NULL,
    salary        DECIMAL(10, 2) NOT NULL CHECK (salary > 0),
    hire_date     DATE           DEFAULT (CURRENT_DATE) NOT NULL,
    is_active     BOOLEAN        DEFAULT TRUE NOT NULL,
    bio           TEXT,
    metadata      JSON,
    CONSTRAINT fk_emp_dept FOREIGN KEY (department_id) REFERENCES departments(department_id),
    CONSTRAINT fk_emp_mgr  FOREIGN KEY (manager_id) REFERENCES employees(employee_id)
);

CREATE INDEX idx_employees_dept ON employees(department_id);
CREATE INDEX idx_employees_mgr  ON employees(manager_id);

CREATE TABLE customers (
    customer_id  INT AUTO_INCREMENT PRIMARY KEY,
    company_name VARCHAR(120) NOT NULL,
    tier         VARCHAR(20)  DEFAULT 'STANDARD' CHECK (tier IN ('STANDARD', 'GOLD', 'ENTERPRISE')),
    country      VARCHAR(60)  DEFAULT 'US',
    profile_json JSON,
    created_at   TIMESTAMP    DEFAULT CURRENT_TIMESTAMP NOT NULL
);

CREATE TABLE orders (
    order_id     INT AUTO_INCREMENT PRIMARY KEY,
    customer_id  INT            NOT NULL,
    sales_rep_id INT,
    order_status VARCHAR(20)    DEFAULT 'PENDING' CHECK (order_status IN ('PENDING', 'PAID', 'SHIPPED', 'CANCELLED')),
    order_total  DECIMAL(12, 2) DEFAULT 0 NOT NULL,
    ordered_at   TIMESTAMP      DEFAULT CURRENT_TIMESTAMP NOT NULL,
    notes        TEXT,
    CONSTRAINT fk_ord_cust FOREIGN KEY (customer_id) REFERENCES customers(customer_id),
    CONSTRAINT fk_ord_rep  FOREIGN KEY (sales_rep_id) REFERENCES employees(employee_id)
);

CREATE INDEX idx_orders_customer ON orders(customer_id);
CREATE INDEX idx_orders_status   ON orders(order_status);

CREATE TABLE order_items (
    order_item_id INT AUTO_INCREMENT PRIMARY KEY,
    order_id      INT            NOT NULL,
    sku           VARCHAR(40)    NOT NULL,
    product_name  VARCHAR(120)   NOT NULL,
    quantity      INT            NOT NULL CHECK (quantity > 0),
    unit_price    DECIMAL(10, 2) NOT NULL CHECK (unit_price >= 0),
    CONSTRAINT fk_item_ord FOREIGN KEY (order_id) REFERENCES orders(order_id) ON DELETE CASCADE
);

CREATE INDEX idx_order_items_order ON order_items(order_id);

INSERT INTO departments (department_id, department_name, location, budget) VALUES
  (10, 'Engineering', 'San Francisco', 2500000),
  (20, 'Data Platform', 'New York', 1800000),
  (30, 'Sales', 'Austin', 1200000),
  (40, 'Finance', 'Chicago', 950000);

INSERT INTO employees (employee_id, department_id, manager_id, first_name, last_name, email, job_title, salary, bio, metadata) VALUES
  (100, 10, NULL, 'Ada', 'Lovelace', 'ada@acme.test', 'VP Engineering', 240000, 'Leads core platform engineering.', '{"skills":["MySQL","Oracle","Lua","Rust"],"level":"L8","remote":false}'),
  (101, 10, 100, 'Linus', 'Torvalds', 'linus@acme.test', 'Principal Engineer', 215000, 'Systems performance specialist.', '{"skills":["C","Linux","SQL Tuning"],"level":"L7","remote":true}'),
  (102, 20, 100, 'Grace', 'Hopper', 'grace@acme.test', 'Staff Data Architect', 205000, 'Designs relational and analytical warehouses.', '{"skills":["MySQL","DuckDB","Python"],"level":"L7","remote":true}'),
  (103, 30, 100, 'Alan', 'Turing', 'alan@acme.test', 'Enterprise Account Lead', 165000, 'Manages strategic accounts.', '{"skills":["Negotiation","Analytics"],"level":"L6","remote":false}'),
  (104, 40, 100, 'Katherine', 'Johnson', 'katherine@acme.test', 'Principal Financial Analyst', 175000, 'Financial forecasting and modeling.', '{"skills":["Modeling","SQL","Risk"],"level":"L6","remote":false}');

INSERT INTO customers (customer_id, company_name, tier, country) VALUES
  (1, 'Hyperion Cloud Inc.', 'ENTERPRISE', 'US'),
  (2, 'Nordic Analytics AB', 'GOLD', 'SE'),
  (3, 'Kestrel Robotics Ltd.', 'STANDARD', 'UK');

INSERT INTO orders (order_id, customer_id, sales_rep_id, order_status, order_total, notes) VALUES
  (1001, 1, 103, 'PAID', 48500.00, 'Annual enterprise database license'),
  (1002, 2, 103, 'SHIPPED', 19200.00, 'Analytics cluster expansion'),
  (1003, 3, 103, 'PENDING', 6400.00, 'Initial starter pack');

INSERT INTO order_items (order_id, sku, product_name, quantity, unit_price) VALUES
  (1001, 'ENT-DB-01', 'Enterprise DB Core License', 2, 20000.00),
  (1001, 'SUP-24X7', '24x7 Priority Support', 1, 8500.00),
  (1002, 'ANA-NODE', 'Analytics Worker Node', 4, 4800.00),
  (1003, 'DEV-KIT', 'Developer Edition Pack', 2, 3200.00);

CREATE OR REPLACE VIEW v_order_summary AS
SELECT o.order_id,
       c.company_name,
       c.tier,
       o.order_status,
       o.order_total,
       COUNT(oi.order_item_id) AS item_count,
       o.ordered_at
  FROM orders o
  JOIN customers c ON c.customer_id = o.customer_id
  LEFT JOIN order_items oi ON oi.order_id = o.order_id
 GROUP BY o.order_id, c.company_name, c.tier, o.order_status, o.order_total, o.ordered_at;
