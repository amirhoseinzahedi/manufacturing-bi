/*
  07_create_etl_control.sql
  Control tables of the ETL (schema etl) and the link from every fact table to its batch.
  Rule codes and treatments: docs/etl_rules.md. Run after 02_create_facts.sql.

  etl.etl_batch          one row per ETL run (start, end, status, watermark)
  etl.dq_rule            catalog of the cleaning rules (code, source file, action, description)
  etl.dq_log             how many rows each rule touched in each batch
  etl.dq_rejected_rows   quarantine: every rejected row, with the rule and the original values
  etl.reconciliation     source rows = duplicates + rejected + loaded, per file and batch

  Safe to run more than once.
*/
USE ManufacturingBI;
GO

/* ---------------------------------------------------------------- etl_batch */
IF OBJECT_ID(N'etl.etl_batch', N'U') IS NULL
CREATE TABLE etl.etl_batch (
    etl_batch_id    INT IDENTITY(1,1) NOT NULL,
    started_at      DATETIME2(0)  NOT NULL CONSTRAINT DF_etl_batch_started_at  DEFAULT (SYSDATETIME()),
    finished_at     DATETIME2(0)  NULL,
    status          VARCHAR(20)   NOT NULL CONSTRAINT DF_etl_batch_status      DEFAULT ('Running'),
    watermark_date  DATE          NULL,      -- highest source_load_date processed by this batch
    triggered_by    NVARCHAR(128) NULL       CONSTRAINT DF_etl_batch_triggered DEFAULT (SUSER_SNAME()),
    notes           NVARCHAR(500) NULL,
    CONSTRAINT PK_etl_batch PRIMARY KEY CLUSTERED (etl_batch_id),
    CONSTRAINT CK_etl_batch_status CHECK (status IN ('Running', 'Succeeded', 'Failed'))
);
GO

/* ------------------------------------------------------------------ dq_rule */
IF OBJECT_ID(N'etl.dq_rule', N'U') IS NULL
CREATE TABLE etl.dq_rule (
    rule_code     VARCHAR(10)   NOT NULL,
    source_table  VARCHAR(50)   NOT NULL,   -- raw_production, ..., or ALL
    rule_name     VARCHAR(60)   NOT NULL,
    action        VARCHAR(20)   NOT NULL,
    description   NVARCHAR(300) NOT NULL,
    CONSTRAINT PK_dq_rule PRIMARY KEY CLUSTERED (rule_code),
    CONSTRAINT CK_dq_rule_action CHECK (action IN ('DROPPED', 'CORRECTED', 'REJECTED', 'MAPPED_TO_UNKNOWN', 'INFO'))
);
GO

INSERT etl.dq_rule (rule_code, source_table, rule_name, action, description)
SELECT v.rule_code, v.source_table, v.rule_name, v.action, v.description
FROM (VALUES
    ('P01', 'raw_production',      'DUPLICATE_ROW',          'DROPPED',           N'Same record_id more than once: keep the first copy'),
    ('P02', 'raw_production',      'STD_MACHINE_CODE',       'CORRECTED',         N'Trim, upper-case, remove "-", zero-pad machine code to Mnn'),
    ('P03', 'raw_production',      'STD_SHIFT_CODE',         'CORRECTED',         N'Trim, upper-case, remove spaces from shift code (S1, S2, S3)'),
    ('P04', 'raw_production',      'INVALID_COUNTS',         'REJECTED',          N'A count is negative, or good + scrap differs from total'),
    ('P05', 'raw_production',      'RUN_EXCEEDS_PLANNED',    'REJECTED',          N'Planned <= 0, run < 0 or run greater than planned minutes'),
    ('P06', 'raw_production',      'MISSING_PRODUCT',        'MAPPED_TO_UNKNOWN', N'Empty product code: load with product_key = -1'),
    ('P07', 'raw_production',      'ZERO_CYCLE_TIME',        'CORRECTED',         N'Cycle time 0: replace with the product master value, NULL if product unknown'),
    ('P08', 'raw_production',      'LATE_ARRIVING',          'INFO',              N'Loaded more than 1 day after the production day; stored under the production date'),
    ('D01', 'raw_downtime_events', 'DUPLICATE_ROW',          'DROPPED',           N'Same event_id more than once: keep the first copy'),
    ('D02', 'raw_downtime_events', 'STD_MACHINE_CODE',       'CORRECTED',         N'Same standardization as P02'),
    ('D03', 'raw_downtime_events', 'INVALID_DURATION',       'REJECTED',          N'Duration <= 0 or stop_end before stop_start'),
    ('D04', 'raw_downtime_events', 'MISSING_REASON',         'MAPPED_TO_UNKNOWN', N'Empty reason code: load with stop_reason_key = -1'),
    ('D05', 'raw_downtime_events', 'LATE_ARRIVING',          'INFO',              N'Loaded more than 1 day after the production day'),
    ('Q01', 'raw_quality_defects', 'DUPLICATE_ROW',          'DROPPED',           N'Same defect_id more than once: keep the first copy'),
    ('Q02', 'raw_quality_defects', 'STD_MACHINE_CODE',       'CORRECTED',         N'Same standardization as P02'),
    ('Q03', 'raw_quality_defects', 'PRODUCT_NOT_FOUND',      'MAPPED_TO_UNKNOWN', N'No loaded production row for the same day, machine and shift: product_key = -1'),
    ('Q04', 'raw_quality_defects', 'LATE_ARRIVING',          'INFO',              N'Loaded more than 1 day after the production day'),
    ('Q05', 'raw_quality_defects', 'INVALID_QTY',            'REJECTED',          N'Negative defect quantity'),
    ('S01', 'raw_sales_orders',    'DUPLICATE_ROW',          'DROPPED',           N'Same order_id more than once: keep the first copy'),
    ('S02', 'raw_sales_orders',    'MISSING_CUSTOMER',       'MAPPED_TO_UNKNOWN', N'Empty customer code: load with customer_key = -1'),
    ('S03', 'raw_sales_orders',    'NEGATIVE_QTY_DELIVERED', 'REJECTED',          N'Negative delivered quantity'),
    ('G01', 'ALL',                 'UNMATCHED_DIMENSION_KEY','MAPPED_TO_UNKNOWN', N'A cleaned business code is not found in its dimension: key -1')
) AS v (rule_code, source_table, rule_name, action, description)
WHERE NOT EXISTS (SELECT 1 FROM etl.dq_rule AS r WHERE r.rule_code = v.rule_code);
GO

/* ------------------------------------------------------------------- dq_log */
IF OBJECT_ID(N'etl.dq_log', N'U') IS NULL
CREATE TABLE etl.dq_log (
    dq_log_id     BIGINT IDENTITY(1,1) NOT NULL,
    etl_batch_id  INT          NOT NULL,
    rule_code     VARCHAR(10)  NOT NULL,
    row_count     INT          NOT NULL,
    logged_at     DATETIME2(0) NOT NULL CONSTRAINT DF_dq_log_logged_at DEFAULT (SYSDATETIME()),
    CONSTRAINT PK_dq_log PRIMARY KEY CLUSTERED (dq_log_id),
    CONSTRAINT UQ_dq_log_batch_rule UNIQUE (etl_batch_id, rule_code),
    CONSTRAINT FK_dq_log_etl_batch FOREIGN KEY (etl_batch_id) REFERENCES etl.etl_batch (etl_batch_id),
    CONSTRAINT FK_dq_log_dq_rule   FOREIGN KEY (rule_code)    REFERENCES etl.dq_rule (rule_code),
    CONSTRAINT CK_dq_log_row_count CHECK (row_count >= 0)
);
GO

/* ------------------------------------------------------------ dq_rejected_rows */
IF OBJECT_ID(N'etl.dq_rejected_rows', N'U') IS NULL
CREATE TABLE etl.dq_rejected_rows (
    rejected_id   BIGINT IDENTITY(1,1) NOT NULL,
    etl_batch_id  INT           NOT NULL,
    rule_code     VARCHAR(10)   NOT NULL,
    source_table  VARCHAR(50)   NOT NULL,
    source_key    VARCHAR(50)   NOT NULL,    -- record_id, event_id, defect_id or order_id
    row_payload   NVARCHAR(1000) NOT NULL,   -- the original row as text
    logged_at     DATETIME2(0)  NOT NULL CONSTRAINT DF_dq_rejected_logged_at DEFAULT (SYSDATETIME()),
    CONSTRAINT PK_dq_rejected_rows PRIMARY KEY CLUSTERED (rejected_id),
    CONSTRAINT FK_dq_rejected_etl_batch FOREIGN KEY (etl_batch_id) REFERENCES etl.etl_batch (etl_batch_id),
    CONSTRAINT FK_dq_rejected_dq_rule   FOREIGN KEY (rule_code)    REFERENCES etl.dq_rule (rule_code)
);
GO

/* ----------------------------------------------------------- reconciliation */
IF OBJECT_ID(N'etl.reconciliation', N'U') IS NULL
CREATE TABLE etl.reconciliation (
    reconciliation_id   INT IDENTITY(1,1) NOT NULL,
    etl_batch_id        INT         NOT NULL,
    source_table        VARCHAR(50) NOT NULL,
    source_rows         INT         NOT NULL,
    duplicates_dropped  INT         NOT NULL,
    rejected_rows       INT         NOT NULL,
    loaded_rows         INT         NOT NULL,
    difference          AS (source_rows - duplicates_dropped - rejected_rows - loaded_rows) PERSISTED,  -- must be 0
    CONSTRAINT PK_reconciliation PRIMARY KEY CLUSTERED (reconciliation_id),
    CONSTRAINT UQ_reconciliation_batch_table UNIQUE (etl_batch_id, source_table),
    CONSTRAINT FK_reconciliation_etl_batch FOREIGN KEY (etl_batch_id) REFERENCES etl.etl_batch (etl_batch_id)
);
GO

/* ---------------------------------------- facts point to the batch that loaded them */
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_fact_production_etl_batch')
    ALTER TABLE dwh.fact_production ADD CONSTRAINT FK_fact_production_etl_batch
        FOREIGN KEY (etl_batch_id) REFERENCES etl.etl_batch (etl_batch_id);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_fact_downtime_etl_batch')
    ALTER TABLE dwh.fact_downtime ADD CONSTRAINT FK_fact_downtime_etl_batch
        FOREIGN KEY (etl_batch_id) REFERENCES etl.etl_batch (etl_batch_id);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_fact_defect_etl_batch')
    ALTER TABLE dwh.fact_defect ADD CONSTRAINT FK_fact_defect_etl_batch
        FOREIGN KEY (etl_batch_id) REFERENCES etl.etl_batch (etl_batch_id);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_fact_sales_etl_batch')
    ALTER TABLE dwh.fact_sales ADD CONSTRAINT FK_fact_sales_etl_batch
        FOREIGN KEY (etl_batch_id) REFERENCES etl.etl_batch (etl_batch_id);
GO
