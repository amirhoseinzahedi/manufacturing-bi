/*
  02_create_facts.sql
  Creates the 4 fact tables of the star schema in schema dwh.
  Design reference: docs/data_model.md (section 3). Run after 01_create_dimensions.sql.

  Conventions
  - Grain is stated above every table.
  - Every foreign key points to a dimension; unmatched codes map to the Unknown member (-1) in the ETL.
  - source_*_id is UNIQUE: it makes a second ETL run unable to insert the same source row twice (AC-01).
  - CHECK constraints reject impossible values even if the ETL has a bug.
  - Computed PERSISTED columns keep derived measures consistent (no ETL can fill them wrongly).
  - etl_batch_id has no foreign key yet: etl.etl_batch is created in the ETL logging step.
  - Indexes beyond the primary key are added later, in the performance step (tables are small).
*/
USE ManufacturingBI;
GO

/* --------------------------------------------------------- fact_production */
-- Grain: one machine, in one shift, on one production day.
IF OBJECT_ID(N'dwh.fact_production', N'U') IS NULL
CREATE TABLE dwh.fact_production (
    production_key     BIGINT IDENTITY(1,1) NOT NULL,
    date_key           INT           NOT NULL,
    line_key           INT           NOT NULL,
    machine_key        INT           NOT NULL,
    shift_key          INT           NOT NULL,
    product_key        INT           NOT NULL,
    source_record_id   INT           NOT NULL,
    planned_minutes    INT           NOT NULL,
    run_minutes        INT           NOT NULL,
    downtime_minutes   AS (planned_minutes - run_minutes) PERSISTED,
    ideal_cycle_sec    INT           NULL,
    ideal_run_minutes  AS (CAST(total_count * ideal_cycle_sec / 60.0 AS DECIMAL(12,2))) PERSISTED,
    total_count        INT           NOT NULL,
    good_count         INT           NOT NULL,
    scrap_count        INT           NOT NULL,
    etl_batch_id       INT           NOT NULL,
    source_load_date   DATE          NOT NULL,
    CONSTRAINT PK_fact_production PRIMARY KEY CLUSTERED (production_key),
    CONSTRAINT UQ_fact_production_source UNIQUE (source_record_id),
    CONSTRAINT FK_fact_production_dim_date    FOREIGN KEY (date_key)    REFERENCES dwh.dim_date (date_key),
    CONSTRAINT FK_fact_production_dim_line    FOREIGN KEY (line_key)    REFERENCES dwh.dim_line (line_key),
    CONSTRAINT FK_fact_production_dim_machine FOREIGN KEY (machine_key) REFERENCES dwh.dim_machine (machine_key),
    CONSTRAINT FK_fact_production_dim_shift   FOREIGN KEY (shift_key)   REFERENCES dwh.dim_shift (shift_key),
    CONSTRAINT FK_fact_production_dim_product FOREIGN KEY (product_key) REFERENCES dwh.dim_product (product_key),
    CONSTRAINT CK_fact_production_minutes CHECK (planned_minutes > 0 AND run_minutes >= 0 AND run_minutes <= planned_minutes),
    CONSTRAINT CK_fact_production_counts  CHECK (total_count >= 0 AND good_count >= 0 AND scrap_count >= 0
                                                 AND good_count + scrap_count = total_count),
    CONSTRAINT CK_fact_production_cycle   CHECK (ideal_cycle_sec IS NULL OR ideal_cycle_sec > 0)
);
GO

/* ----------------------------------------------------------- fact_downtime */
-- Grain: one stop event of one machine.
IF OBJECT_ID(N'dwh.fact_downtime', N'U') IS NULL
CREATE TABLE dwh.fact_downtime (
    downtime_key      BIGINT IDENTITY(1,1) NOT NULL,
    date_key          INT           NOT NULL,
    line_key          INT           NOT NULL,
    machine_key       INT           NOT NULL,
    shift_key         INT           NOT NULL,
    stop_reason_key   INT           NOT NULL,
    source_event_id   INT           NOT NULL,
    stop_start        DATETIME2(0)  NOT NULL,
    stop_end          DATETIME2(0)  NOT NULL,
    duration_min      INT           NOT NULL,
    etl_batch_id      INT           NOT NULL,
    source_load_date  DATE          NOT NULL,
    CONSTRAINT PK_fact_downtime PRIMARY KEY CLUSTERED (downtime_key),
    CONSTRAINT UQ_fact_downtime_source UNIQUE (source_event_id),
    CONSTRAINT FK_fact_downtime_dim_date        FOREIGN KEY (date_key)        REFERENCES dwh.dim_date (date_key),
    CONSTRAINT FK_fact_downtime_dim_line        FOREIGN KEY (line_key)        REFERENCES dwh.dim_line (line_key),
    CONSTRAINT FK_fact_downtime_dim_machine     FOREIGN KEY (machine_key)     REFERENCES dwh.dim_machine (machine_key),
    CONSTRAINT FK_fact_downtime_dim_shift       FOREIGN KEY (shift_key)       REFERENCES dwh.dim_shift (shift_key),
    CONSTRAINT FK_fact_downtime_dim_stop_reason FOREIGN KEY (stop_reason_key) REFERENCES dwh.dim_stop_reason (stop_reason_key),
    CONSTRAINT CK_fact_downtime_duration CHECK (duration_min > 0),
    CONSTRAINT CK_fact_downtime_times    CHECK (stop_end >= stop_start)
);
GO

/* ------------------------------------------------------------- fact_defect */
-- Grain: one defect type, for one machine, in one shift, on one day.
IF OBJECT_ID(N'dwh.fact_defect', N'U') IS NULL
CREATE TABLE dwh.fact_defect (
    defect_key        BIGINT IDENTITY(1,1) NOT NULL,
    date_key          INT   NOT NULL,
    line_key          INT   NOT NULL,
    machine_key       INT   NOT NULL,
    shift_key         INT   NOT NULL,
    product_key       INT   NOT NULL,   -- looked up from fact_production (source has no product)
    defect_type_key   INT   NOT NULL,
    source_defect_id  INT   NOT NULL,
    defect_qty        INT   NOT NULL,
    etl_batch_id      INT   NOT NULL,
    source_load_date  DATE  NOT NULL,
    CONSTRAINT PK_fact_defect PRIMARY KEY CLUSTERED (defect_key),
    CONSTRAINT UQ_fact_defect_source UNIQUE (source_defect_id),
    CONSTRAINT FK_fact_defect_dim_date        FOREIGN KEY (date_key)        REFERENCES dwh.dim_date (date_key),
    CONSTRAINT FK_fact_defect_dim_line        FOREIGN KEY (line_key)        REFERENCES dwh.dim_line (line_key),
    CONSTRAINT FK_fact_defect_dim_machine     FOREIGN KEY (machine_key)     REFERENCES dwh.dim_machine (machine_key),
    CONSTRAINT FK_fact_defect_dim_shift       FOREIGN KEY (shift_key)       REFERENCES dwh.dim_shift (shift_key),
    CONSTRAINT FK_fact_defect_dim_product     FOREIGN KEY (product_key)     REFERENCES dwh.dim_product (product_key),
    CONSTRAINT FK_fact_defect_dim_defect_type FOREIGN KEY (defect_type_key) REFERENCES dwh.dim_defect_type (defect_type_key),
    CONSTRAINT CK_fact_defect_qty CHECK (defect_qty >= 0)
);
GO

/* -------------------------------------------------------------- fact_sales */
-- Grain: one order line. Rows are UPDATED when an order changes (Open -> Delivered), see data_model.md 3.4.
IF OBJECT_ID(N'dwh.fact_sales', N'U') IS NULL
CREATE TABLE dwh.fact_sales (
    sales_key          BIGINT IDENTITY(1,1) NOT NULL,
    order_date_key     INT           NOT NULL,
    promised_date_key  INT           NOT NULL,
    delivery_date_key  INT           NOT NULL CONSTRAINT DF_fact_sales_delivery_date_key DEFAULT (-1),
    line_key           INT           NOT NULL,
    customer_key       INT           NOT NULL,
    product_key        INT           NOT NULL,
    source_order_id    VARCHAR(20)   NOT NULL,
    order_status       VARCHAR(20)   NOT NULL,
    qty_ordered        INT           NOT NULL,
    qty_delivered      INT           NOT NULL,
    unit_price         DECIMAL(10,2) NOT NULL,
    order_amount       AS (CAST(qty_ordered   * unit_price AS DECIMAL(14,2))) PERSISTED,
    delivered_amount   AS (CAST(qty_delivered * unit_price AS DECIMAL(14,2))) PERSISTED,
    days_late          INT           NULL,   -- delivery_date - promised_date; NULL until delivered
    is_on_time         BIT           NULL,   -- NULL until delivered
    etl_batch_id       INT           NOT NULL,
    source_load_date   DATE          NOT NULL,
    CONSTRAINT PK_fact_sales PRIMARY KEY CLUSTERED (sales_key),
    CONSTRAINT UQ_fact_sales_source UNIQUE (source_order_id),
    CONSTRAINT FK_fact_sales_order_date    FOREIGN KEY (order_date_key)    REFERENCES dwh.dim_date (date_key),
    CONSTRAINT FK_fact_sales_promised_date FOREIGN KEY (promised_date_key) REFERENCES dwh.dim_date (date_key),
    CONSTRAINT FK_fact_sales_delivery_date FOREIGN KEY (delivery_date_key) REFERENCES dwh.dim_date (date_key),
    CONSTRAINT FK_fact_sales_dim_line      FOREIGN KEY (line_key)          REFERENCES dwh.dim_line (line_key),
    CONSTRAINT FK_fact_sales_dim_customer  FOREIGN KEY (customer_key)      REFERENCES dwh.dim_customer (customer_key),
    CONSTRAINT FK_fact_sales_dim_product   FOREIGN KEY (product_key)       REFERENCES dwh.dim_product (product_key),
    CONSTRAINT CK_fact_sales_status CHECK (order_status IN ('Open', 'Delivered', 'Cancelled')),
    CONSTRAINT CK_fact_sales_qty    CHECK (qty_ordered > 0 AND qty_delivered >= 0),
    CONSTRAINT CK_fact_sales_price  CHECK (unit_price >= 0)
);
GO
