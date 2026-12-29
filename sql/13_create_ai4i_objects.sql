/*
  13_create_ai4i_objects.sql
  Objects for the public dataset AI4I 2020 Predictive Maintenance (docs/public_data.md).
  The dataset is kept apart from the plant tables: it has its own dimension and fact table and
  is never related to dim_machine, dim_line or any other plant table.

  stg.raw_ai4i                 staging copy of data/real/ai4i2020.csv (all text)
  dwh.dim_product_type         quality variant of the product: L, M, H (+ Unknown)
  dwh.fact_machine_reading     one row per reading (one row of the file)
  + three data-quality rules (A01 to A03) in etl.dq_rule

  Run after 07_create_etl_control.sql. Safe to run more than once.
*/
USE ManufacturingBI;
GO

/* ------------------------------------------------------------------ staging */
IF OBJECT_ID(N'stg.raw_ai4i', N'U') IS NULL
CREATE TABLE stg.raw_ai4i (
    udi                  VARCHAR(100) NULL,   -- column order = column order of the file
    product_id           VARCHAR(100) NULL,
    type                 VARCHAR(100) NULL,
    air_temperature      VARCHAR(100) NULL,
    process_temperature  VARCHAR(100) NULL,
    rotational_speed     VARCHAR(100) NULL,
    torque               VARCHAR(100) NULL,
    tool_wear            VARCHAR(100) NULL,
    machine_failure      VARCHAR(100) NULL,
    twf                  VARCHAR(100) NULL,
    hdf                  VARCHAR(100) NULL,
    pwf                  VARCHAR(100) NULL,
    osf                  VARCHAR(100) NULL,
    rnf                  VARCHAR(100) NULL
);
GO

/* ------------------------------------------------------------ dim_product_type */
IF OBJECT_ID(N'dwh.dim_product_type', N'U') IS NULL
CREATE TABLE dwh.dim_product_type (
    product_type_key  INT IDENTITY(1,1) NOT NULL,
    type_code         VARCHAR(10)       NOT NULL,
    type_name         NVARCHAR(50)      NOT NULL,
    CONSTRAINT PK_dim_product_type PRIMARY KEY CLUSTERED (product_type_key),
    CONSTRAINT UQ_dim_product_type_code UNIQUE (type_code)
);
GO
IF NOT EXISTS (SELECT 1 FROM dwh.dim_product_type WHERE product_type_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_product_type ON;
    INSERT dwh.dim_product_type (product_type_key, type_code, type_name) VALUES (-1, 'UNKNOWN', N'Unknown');
    SET IDENTITY_INSERT dwh.dim_product_type OFF;
END
GO
INSERT dwh.dim_product_type (type_code, type_name)
SELECT v.type_code, v.type_name
FROM (VALUES ('L', N'Low quality variant'), ('M', N'Medium quality variant'), ('H', N'High quality variant'))
     AS v (type_code, type_name)
WHERE NOT EXISTS (SELECT 1 FROM dwh.dim_product_type AS t WHERE t.type_code = v.type_code);
GO

/* ------------------------------------------------------- fact_machine_reading */
-- Grain: one reading = one row of the source file.
IF OBJECT_ID(N'dwh.fact_machine_reading', N'U') IS NULL
CREATE TABLE dwh.fact_machine_reading (
    reading_key            BIGINT IDENTITY(1,1) NOT NULL,
    source_udi             INT           NOT NULL,   -- UDI of the file, unique
    product_id             VARCHAR(20)   NOT NULL,   -- Product ID of the file (degenerate attribute)
    product_type_key       INT           NOT NULL,
    air_temperature_k      DECIMAL(6,1)  NOT NULL,
    process_temperature_k  DECIMAL(6,1)  NOT NULL,
    rotational_speed_rpm   INT           NOT NULL,
    torque_nm              DECIMAL(6,1)  NOT NULL,
    tool_wear_min          INT           NOT NULL,
    machine_failure        BIT           NOT NULL,   -- the label of the file
    twf                    BIT           NOT NULL,   -- tool wear failure
    hdf                    BIT           NOT NULL,   -- heat dissipation failure
    pwf                    BIT           NOT NULL,   -- power failure
    osf                    BIT           NOT NULL,   -- overstrain failure
    rnf                    BIT           NOT NULL,   -- random failure
    failure_mode_count     AS (CAST(twf AS INT) + CAST(hdf AS INT) + CAST(pwf AS INT) + CAST(osf AS INT) + CAST(rnf AS INT)) PERSISTED,
    etl_batch_id           INT           NOT NULL,
    CONSTRAINT PK_fact_machine_reading PRIMARY KEY CLUSTERED (reading_key),
    CONSTRAINT UQ_fact_machine_reading_source UNIQUE (source_udi),
    CONSTRAINT FK_fact_machine_reading_product_type FOREIGN KEY (product_type_key) REFERENCES dwh.dim_product_type (product_type_key),
    CONSTRAINT FK_fact_machine_reading_etl_batch    FOREIGN KEY (etl_batch_id)     REFERENCES etl.etl_batch (etl_batch_id),
    CONSTRAINT CK_fact_machine_reading_values CHECK (air_temperature_k > 0 AND process_temperature_k > 0
                                                     AND rotational_speed_rpm > 0 AND torque_nm >= 0 AND tool_wear_min >= 0)
);
GO

/* ------------------------------------------------------------------ rules */
INSERT etl.dq_rule (rule_code, source_table, rule_name, action, description)
SELECT v.rule_code, v.source_table, v.rule_name, v.action, v.description
FROM (VALUES
    ('A01', 'raw_ai4i', 'DUPLICATE_ROW',        'DROPPED',  N'Same UDI more than once: keep the first copy'),
    ('A02', 'raw_ai4i', 'INVALID_VALUE',        'REJECTED', N'UDI or a measurement is missing or not a number, type is not L, M or H, or a failure flag is not 0 or 1'),
    ('A03', 'raw_ai4i', 'LABEL_MODE_MISMATCH',  'INFO',     N'Machine failure label disagrees with the five failure-mode flags. The row is loaded as it is in the source.')
) AS v (rule_code, source_table, rule_name, action, description)
WHERE NOT EXISTS (SELECT 1 FROM etl.dq_rule AS r WHERE r.rule_code = v.rule_code);
GO
