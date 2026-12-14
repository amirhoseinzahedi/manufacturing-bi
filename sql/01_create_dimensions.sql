/*
  01_create_dimensions.sql
  Creates the 8 dimension tables of the star schema in schema dwh.
  Design reference: docs/data_model.md (sections 1 and 4).

  Conventions
  - Every dimension has an integer surrogate key (*_key). IDENTITY for all dimensions except dim_date,
    which uses the smart key yyyymmdd.
  - Business codes are UNIQUE (except dim_machine, which is SCD Type 2).
  - Every dimension has an "Unknown" member with key -1. Facts that cannot be matched point to it
    instead of being dropped.
  - Safe to run more than once: tables and unknown rows are only created if missing.
*/
USE ManufacturingBI;
GO

/* ---------------------------------------------------------------- dim_date */
IF OBJECT_ID(N'dwh.dim_date', N'U') IS NULL
CREATE TABLE dwh.dim_date (
    date_key            INT          NOT NULL,   -- yyyymmdd, e.g. 20260315; -1 = unknown
    full_date           DATE         NOT NULL,
    [year]              SMALLINT     NOT NULL,
    [quarter]           TINYINT      NOT NULL,
    month_number        TINYINT      NOT NULL,
    month_name          NVARCHAR(20) NOT NULL,
    day_of_month        TINYINT      NOT NULL,
    day_of_week_number  TINYINT      NOT NULL,   -- 1 = Saturday ... 7 = Friday (plant calendar)
    day_name            NVARCHAR(20) NOT NULL,
    iso_week            TINYINT      NOT NULL,
    is_weekend          BIT          NOT NULL,   -- Friday
    is_holiday          BIT          NOT NULL,
    jalali_year         SMALLINT     NOT NULL,
    jalali_month_number TINYINT      NOT NULL,
    jalali_month_name   NVARCHAR(20) NOT NULL,
    jalali_day          TINYINT      NOT NULL,
    jalali_year_month   VARCHAR(10)  NOT NULL,   -- e.g. 1405-01
    CONSTRAINT PK_dim_date PRIMARY KEY CLUSTERED (date_key),
    CONSTRAINT UQ_dim_date_full_date UNIQUE (full_date)
);
GO
IF NOT EXISTS (SELECT 1 FROM dwh.dim_date WHERE date_key = -1)
INSERT dwh.dim_date (date_key, full_date, [year], [quarter], month_number, month_name, day_of_month,
                     day_of_week_number, day_name, iso_week, is_weekend, is_holiday,
                     jalali_year, jalali_month_number, jalali_month_name, jalali_day, jalali_year_month)
VALUES (-1, '1900-01-01', 1900, 1, 1, N'Unknown', 1, 1, N'Unknown', 1, 0, 0, 1278, 1, N'Unknown', 1, 'Unknown');
GO

/* ---------------------------------------------------------------- dim_line */
IF OBJECT_ID(N'dwh.dim_line', N'U') IS NULL
CREATE TABLE dwh.dim_line (
    line_key   INT IDENTITY(1,1) NOT NULL,
    line_code  VARCHAR(20)       NOT NULL,
    line_name  NVARCHAR(100)     NOT NULL,
    CONSTRAINT PK_dim_line PRIMARY KEY CLUSTERED (line_key),
    CONSTRAINT UQ_dim_line_code UNIQUE (line_code)
);
GO
IF NOT EXISTS (SELECT 1 FROM dwh.dim_line WHERE line_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_line ON;
    INSERT dwh.dim_line (line_key, line_code, line_name) VALUES (-1, 'UNKNOWN', N'Unknown');
    SET IDENTITY_INSERT dwh.dim_line OFF;
END
GO

/* ------------------------------------------------------------- dim_machine */
-- SCD Type 2: a change creates a new row with a new machine_key; the old row is closed.
IF OBJECT_ID(N'dwh.dim_machine', N'U') IS NULL
CREATE TABLE dwh.dim_machine (
    machine_key   INT IDENTITY(1,1) NOT NULL,
    machine_code  VARCHAR(20)       NOT NULL,
    machine_name  NVARCHAR(100)     NOT NULL,
    line_code     VARCHAR(20)       NOT NULL,   -- descriptive only, not a relationship
    install_year  SMALLINT          NULL,
    valid_from    DATE              NOT NULL CONSTRAINT DF_dim_machine_valid_from DEFAULT ('1900-01-01'),
    valid_to      DATE              NOT NULL CONSTRAINT DF_dim_machine_valid_to   DEFAULT ('9999-12-31'),
    is_current    BIT               NOT NULL CONSTRAINT DF_dim_machine_is_current DEFAULT (1),
    CONSTRAINT PK_dim_machine PRIMARY KEY CLUSTERED (machine_key),
    CONSTRAINT UQ_dim_machine_code_valid_from UNIQUE (machine_code, valid_from)
);
GO
IF NOT EXISTS (SELECT 1 FROM dwh.dim_machine WHERE machine_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_machine ON;
    INSERT dwh.dim_machine (machine_key, machine_code, machine_name, line_code, install_year)
    VALUES (-1, 'UNKNOWN', N'Unknown', 'UNKNOWN', NULL);
    SET IDENTITY_INSERT dwh.dim_machine OFF;
END
GO

/* --------------------------------------------------------------- dim_shift */
IF OBJECT_ID(N'dwh.dim_shift', N'U') IS NULL
CREATE TABLE dwh.dim_shift (
    shift_key   INT IDENTITY(1,1) NOT NULL,
    shift_code  VARCHAR(10)       NOT NULL,
    shift_name  NVARCHAR(50)      NOT NULL,
    start_hour  TINYINT           NULL,
    end_hour    TINYINT           NULL,
    CONSTRAINT PK_dim_shift PRIMARY KEY CLUSTERED (shift_key),
    CONSTRAINT UQ_dim_shift_code UNIQUE (shift_code)
);
GO
IF NOT EXISTS (SELECT 1 FROM dwh.dim_shift WHERE shift_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_shift ON;
    INSERT dwh.dim_shift (shift_key, shift_code, shift_name, start_hour, end_hour)
    VALUES (-1, 'UNKNOWN', N'Unknown', NULL, NULL);
    SET IDENTITY_INSERT dwh.dim_shift OFF;
END
GO

/* ------------------------------------------------------------- dim_product */
IF OBJECT_ID(N'dwh.dim_product', N'U') IS NULL
CREATE TABLE dwh.dim_product (
    product_key      INT IDENTITY(1,1) NOT NULL,
    product_code     VARCHAR(20)       NOT NULL,
    product_name     NVARCHAR(100)     NOT NULL,
    line_code        VARCHAR(20)       NOT NULL,   -- descriptive only, not a relationship
    ideal_cycle_sec  INT               NULL,
    unit_cost        DECIMAL(10,2)     NULL,
    CONSTRAINT PK_dim_product PRIMARY KEY CLUSTERED (product_key),
    CONSTRAINT UQ_dim_product_code UNIQUE (product_code)
);
GO
IF NOT EXISTS (SELECT 1 FROM dwh.dim_product WHERE product_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_product ON;
    INSERT dwh.dim_product (product_key, product_code, product_name, line_code, ideal_cycle_sec, unit_cost)
    VALUES (-1, 'UNKNOWN', N'Unknown', 'UNKNOWN', NULL, NULL);
    SET IDENTITY_INSERT dwh.dim_product OFF;
END
GO

/* ------------------------------------------------------------ dim_customer */
IF OBJECT_ID(N'dwh.dim_customer', N'U') IS NULL
CREATE TABLE dwh.dim_customer (
    customer_key   INT IDENTITY(1,1) NOT NULL,
    customer_code  VARCHAR(20)       NOT NULL,
    customer_name  NVARCHAR(100)     NOT NULL,
    region         NVARCHAR(50)      NULL,
    CONSTRAINT PK_dim_customer PRIMARY KEY CLUSTERED (customer_key),
    CONSTRAINT UQ_dim_customer_code UNIQUE (customer_code)
);
GO
IF NOT EXISTS (SELECT 1 FROM dwh.dim_customer WHERE customer_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_customer ON;
    INSERT dwh.dim_customer (customer_key, customer_code, customer_name, region)
    VALUES (-1, 'UNKNOWN', N'Unknown', NULL);
    SET IDENTITY_INSERT dwh.dim_customer OFF;
END
GO

/* --------------------------------------------------------- dim_stop_reason */
IF OBJECT_ID(N'dwh.dim_stop_reason', N'U') IS NULL
CREATE TABLE dwh.dim_stop_reason (
    stop_reason_key  INT IDENTITY(1,1) NOT NULL,
    reason_code      VARCHAR(20)       NOT NULL,
    reason_name      NVARCHAR(100)     NOT NULL,
    category         VARCHAR(20)       NOT NULL,   -- Planned / Unplanned / Unknown
    is_failure       BIT               NOT NULL CONSTRAINT DF_dim_stop_reason_is_failure DEFAULT (0),
    CONSTRAINT PK_dim_stop_reason PRIMARY KEY CLUSTERED (stop_reason_key),
    CONSTRAINT UQ_dim_stop_reason_code UNIQUE (reason_code),
    CONSTRAINT CK_dim_stop_reason_category CHECK (category IN ('Planned', 'Unplanned', 'Unknown'))
);
GO
IF NOT EXISTS (SELECT 1 FROM dwh.dim_stop_reason WHERE stop_reason_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_stop_reason ON;
    INSERT dwh.dim_stop_reason (stop_reason_key, reason_code, reason_name, category, is_failure)
    VALUES (-1, 'UNKNOWN', N'Unknown', 'Unknown', 0);
    SET IDENTITY_INSERT dwh.dim_stop_reason OFF;
END
GO

/* --------------------------------------------------------- dim_defect_type */
IF OBJECT_ID(N'dwh.dim_defect_type', N'U') IS NULL
CREATE TABLE dwh.dim_defect_type (
    defect_type_key  INT IDENTITY(1,1) NOT NULL,
    defect_code      VARCHAR(20)       NOT NULL,
    defect_name      NVARCHAR(100)     NOT NULL,
    CONSTRAINT PK_dim_defect_type PRIMARY KEY CLUSTERED (defect_type_key),
    CONSTRAINT UQ_dim_defect_type_code UNIQUE (defect_code)
);
GO
IF NOT EXISTS (SELECT 1 FROM dwh.dim_defect_type WHERE defect_type_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_defect_type ON;
    INSERT dwh.dim_defect_type (defect_type_key, defect_code, defect_name) VALUES (-1, 'UNKNOWN', N'Unknown');
    SET IDENTITY_INSERT dwh.dim_defect_type OFF;
END
GO
