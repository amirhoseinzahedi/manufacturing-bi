/*
  04_create_staging.sql
  Staging tables (schema stg): an exact, untouched copy of every source file.

  Rules
  - One table per source file; columns have the SAME names and the SAME ORDER as the CSV header
    (BULK INSERT and SSIS map columns by position).
  - Every column is VARCHAR: staging must accept dirty values (negative numbers, ' s1', 'M-07', empty fields)
    without failing. Cleaning and type conversion happen in the ETL, not here.
  - No keys, no constraints, no defaults: staging is emptied and reloaded on every ETL run.
  Safe to run more than once.
*/
USE ManufacturingBI;
GO

/* ------------------------------------------------------------ raw (ERP/MES) files */
IF OBJECT_ID(N'stg.raw_production', N'U') IS NULL
CREATE TABLE stg.raw_production (
    record_id         VARCHAR(100) NULL,
    prod_date         VARCHAR(100) NULL,
    machine_code      VARCHAR(100) NULL,
    shift_code        VARCHAR(100) NULL,
    line_code         VARCHAR(100) NULL,
    product_code      VARCHAR(100) NULL,
    planned_minutes   VARCHAR(100) NULL,
    run_minutes       VARCHAR(100) NULL,
    ideal_cycle_sec   VARCHAR(100) NULL,
    total_count       VARCHAR(100) NULL,
    good_count        VARCHAR(100) NULL,
    scrap_count       VARCHAR(100) NULL,
    source_load_date  VARCHAR(100) NULL
);
GO
IF OBJECT_ID(N'stg.raw_downtime_events', N'U') IS NULL
CREATE TABLE stg.raw_downtime_events (
    event_id          VARCHAR(100) NULL,
    prod_date         VARCHAR(100) NULL,
    shift_code        VARCHAR(100) NULL,
    machine_code      VARCHAR(100) NULL,
    stop_start        VARCHAR(100) NULL,
    stop_end          VARCHAR(100) NULL,
    duration_min      VARCHAR(100) NULL,
    reason_code       VARCHAR(100) NULL,
    source_load_date  VARCHAR(100) NULL
);
GO
IF OBJECT_ID(N'stg.raw_quality_defects', N'U') IS NULL
CREATE TABLE stg.raw_quality_defects (
    defect_id         VARCHAR(100) NULL,
    prod_date         VARCHAR(100) NULL,
    shift_code        VARCHAR(100) NULL,
    machine_code      VARCHAR(100) NULL,
    defect_code       VARCHAR(100) NULL,
    defect_qty        VARCHAR(100) NULL,
    source_load_date  VARCHAR(100) NULL
);
GO
IF OBJECT_ID(N'stg.raw_sales_orders', N'U') IS NULL
CREATE TABLE stg.raw_sales_orders (
    order_id           VARCHAR(100) NULL,
    customer_code      VARCHAR(100) NULL,
    product_code       VARCHAR(100) NULL,
    order_date         VARCHAR(100) NULL,
    promised_date      VARCHAR(100) NULL,
    delivery_date      VARCHAR(100) NULL,
    qty_ordered        VARCHAR(100) NULL,
    qty_delivered      VARCHAR(100) NULL,
    unit_price         VARCHAR(100) NULL,
    order_status       VARCHAR(100) NULL,
    last_updated_date  VARCHAR(100) NULL
);
GO

/* ------------------------------------------------------------ reference (master data) files */
IF OBJECT_ID(N'stg.ref_lines', N'U') IS NULL
CREATE TABLE stg.ref_lines (
    line_code  VARCHAR(100) NULL,
    line_name  VARCHAR(100) NULL
);
GO
IF OBJECT_ID(N'stg.ref_machines', N'U') IS NULL
CREATE TABLE stg.ref_machines (
    machine_code  VARCHAR(100) NULL,
    machine_name  VARCHAR(100) NULL,
    line_code     VARCHAR(100) NULL,
    install_year  VARCHAR(100) NULL
);
GO
IF OBJECT_ID(N'stg.ref_products', N'U') IS NULL
CREATE TABLE stg.ref_products (
    product_code     VARCHAR(100) NULL,
    product_name     VARCHAR(100) NULL,
    line_code        VARCHAR(100) NULL,
    ideal_cycle_sec  VARCHAR(100) NULL,
    unit_price       VARCHAR(100) NULL,
    unit_cost        VARCHAR(100) NULL
);
GO
IF OBJECT_ID(N'stg.ref_customers', N'U') IS NULL
CREATE TABLE stg.ref_customers (
    customer_code  VARCHAR(100) NULL,
    customer_name  VARCHAR(100) NULL,
    region         VARCHAR(100) NULL
);
GO
IF OBJECT_ID(N'stg.ref_stop_reasons', N'U') IS NULL
CREATE TABLE stg.ref_stop_reasons (
    reason_code  VARCHAR(100) NULL,
    reason_name  VARCHAR(100) NULL,
    category     VARCHAR(100) NULL,
    is_failure   VARCHAR(100) NULL
);
GO
IF OBJECT_ID(N'stg.ref_defect_types', N'U') IS NULL
CREATE TABLE stg.ref_defect_types (
    defect_code  VARCHAR(100) NULL,
    defect_name  VARCHAR(100) NULL
);
GO
IF OBJECT_ID(N'stg.ref_shifts', N'U') IS NULL
CREATE TABLE stg.ref_shifts (
    shift_code  VARCHAR(100) NULL,
    shift_name  VARCHAR(100) NULL,
    start_hour  VARCHAR(100) NULL,
    end_hour    VARCHAR(100) NULL
);
GO
