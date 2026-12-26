/*
  10_create_fact_downtime_defect_procs.sql
  Loads dwh.fact_downtime and dwh.fact_defect (rules D01-D06, Q01-Q06, G01 of docs/etl_rules.md).
  Run after 09_create_fact_production_proc.sql (it uses etl.usp_log_dq).

  Order of a load: dimensions -> fact_production -> fact_downtime -> fact_defect.
  fact_defect needs fact_production: the defect file has no product column, so the product is
  looked up from the production row of the same day, machine and shift.

  Same rules of use as etl.usp_load_fact_production: batch row first, one execution per batch,
  @load_after for incremental loads, @max_load_date OUTPUT for the watermark.
  Safe to run more than once.
*/
USE ManufacturingBI;
GO

/* ------------------------------------------------------------- new rules D06, Q06 */
INSERT etl.dq_rule (rule_code, source_table, rule_name, action, description)
SELECT v.rule_code, v.source_table, v.rule_name, v.action, v.description
FROM (VALUES
    ('D06', 'raw_downtime_events', 'UNPARSABLE_KEY_OR_DATE', 'REJECTED', N'event_id, prod_date or source_load_date is not valid, or prod_date is not in dim_date'),
    ('Q06', 'raw_quality_defects', 'UNPARSABLE_KEY_OR_DATE', 'REJECTED', N'defect_id, prod_date or source_load_date is not valid, or prod_date is not in dim_date')
) AS v (rule_code, source_table, rule_name, action, description)
WHERE NOT EXISTS (SELECT 1 FROM etl.dq_rule AS r WHERE r.rule_code = v.rule_code);
GO

/* ====================================================================== fact_downtime */
CREATE OR ALTER PROCEDURE etl.usp_load_fact_downtime
    @etl_batch_id  INT,
    @load_after    DATE = NULL,
    @max_load_date DATE = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM etl.etl_batch WHERE etl_batch_id = @etl_batch_id)
        THROW 50001, 'Unknown etl_batch_id. Insert a row into etl.etl_batch first.', 1;
    IF EXISTS (SELECT 1 FROM etl.reconciliation WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_downtime_events')
        THROW 50003, 'raw_downtime_events was already loaded in this batch. Create a new batch.', 1;

    DECLARE @source_rows INT, @loaded INT = 0;
    DECLARE @d06 INT, @d01 INT, @d02 INT, @d03 INT, @d04 INT, @d05 INT, @g01 INT;

    BEGIN TRANSACTION;

    CREATE TABLE #w (
        w_id          INT IDENTITY(1,1) PRIMARY KEY,
        state         CHAR(1)       NOT NULL DEFAULT ('L'),   -- L = to load, D = duplicate, R = rejected
        reject_rule   VARCHAR(10)   NULL,
        record_raw    VARCHAR(100)  NULL,
        payload       NVARCHAR(1000) NULL,
        event_id      INT           NULL,
        prod_date     DATE          NULL,
        load_date     DATE          NULL,
        machine_raw   VARCHAR(100)  NULL,
        shift_raw     VARCHAR(100)  NULL,
        reason_raw    VARCHAR(100)  NULL,
        stop_start    DATETIME2(0)  NULL,
        stop_end      DATETIME2(0)  NULL,
        duration      INT           NULL,
        machine_code  VARCHAR(100)  NULL,
        shift_code    VARCHAR(100)  NULL,
        reason_code   VARCHAR(100)  NULL,
        line_code     VARCHAR(100)  NULL,
        dirty_machine BIT           NOT NULL DEFAULT (0),
        machine_key   INT           NULL,
        line_key      INT           NULL,
        shift_key     INT           NULL,
        reason_key    INT           NULL
    );

    INSERT #w (record_raw, payload, event_id, prod_date, load_date, machine_raw, shift_raw, reason_raw,
               stop_start, stop_end, duration)
    SELECT event_id,
           LEFT(CONCAT(event_id, '|', prod_date, '|', shift_code, '|', machine_code, '|', stop_start, '|', stop_end, '|',
                       duration_min, '|', reason_code, '|', source_load_date), 1000),
           TRY_CAST(NULLIF(LTRIM(RTRIM(event_id)), '') AS INT),
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(prod_date)), ''), 23),
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(source_load_date)), ''), 23),
           machine_code, shift_code, reason_code,
           TRY_CONVERT(DATETIME2(0), NULLIF(LTRIM(RTRIM(stop_start)), ''), 120),
           TRY_CONVERT(DATETIME2(0), NULLIF(LTRIM(RTRIM(stop_end)), ''), 120),
           TRY_CAST(NULLIF(LTRIM(RTRIM(duration_min)), '') AS INT)
    FROM stg.raw_downtime_events
    WHERE @load_after IS NULL
       OR TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(source_load_date)), ''), 23) IS NULL
       OR TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(source_load_date)), ''), 23) > @load_after;

    SET @source_rows = @@ROWCOUNT;
    SELECT @max_load_date = MAX(load_date) FROM #w;

    -- D06: key or date unusable
    UPDATE #w SET state = 'R', reject_rule = 'D06'
    WHERE event_id IS NULL OR prod_date IS NULL OR load_date IS NULL
       OR NOT EXISTS (SELECT 1 FROM dwh.dim_date AS d
                      WHERE d.date_key = YEAR(prod_date) * 10000 + MONTH(prod_date) * 100 + DAY(prod_date));
    SET @d06 = @@ROWCOUNT;

    -- D01: duplicates (first copy wins; ids already in the fact table are duplicates too)
    UPDATE w SET state = 'D'
    FROM #w AS w
    JOIN (SELECT w_id, ROW_NUMBER() OVER (PARTITION BY event_id ORDER BY load_date, w_id) AS rn
          FROM #w WHERE state = 'L') AS x ON x.w_id = w.w_id
    WHERE x.rn > 1;

    UPDATE w SET state = 'D'
    FROM #w AS w
    WHERE w.state = 'L'
      AND EXISTS (SELECT 1 FROM dwh.fact_downtime AS f WHERE f.source_event_id = w.event_id);

    SELECT @d01 = COUNT(*) FROM #w WHERE state = 'D';

    -- D02: standardize the machine code (same cleaning as P02). The shift and reason codes are
    -- only trimmed and upper-cased: this source has no problem there, so there is no rule for it.
    UPDATE w
    SET machine_code = CASE WHEN t.m0 LIKE 'M[0-9]' THEN 'M0' + RIGHT(t.m0, 1) ELSE t.m0 END,
        shift_code   = UPPER(REPLACE(LTRIM(RTRIM(w.shift_raw)), ' ', '')),
        reason_code  = NULLIF(UPPER(LTRIM(RTRIM(w.reason_raw))), '')
    FROM #w AS w
    CROSS APPLY (SELECT UPPER(LTRIM(RTRIM(REPLACE(w.machine_raw, '-', '')))) AS m0) AS t
    WHERE w.state = 'L';

    UPDATE #w
    SET dirty_machine = CASE WHEN machine_raw IS NULL THEN 0
                             WHEN machine_raw COLLATE Latin1_General_BIN2 <> machine_code COLLATE Latin1_General_BIN2
                               OR DATALENGTH(machine_raw) <> DATALENGTH(machine_code) THEN 1 ELSE 0 END
    WHERE state = 'L';
    SELECT @d02 = ISNULL(SUM(CAST(dirty_machine AS INT)), 0) FROM #w WHERE state = 'L';

    -- D03: duration or times invalid
    UPDATE #w SET state = 'R', reject_rule = 'D03'
    WHERE state = 'L'
      AND (duration IS NULL OR duration <= 0 OR stop_start IS NULL OR stop_end IS NULL OR stop_end < stop_start);
    SET @d03 = @@ROWCOUNT;

    -- D04: missing reason -> stop_reason_key -1 (reason_code is NULL after cleaning)
    SELECT @d04 = COUNT(*) FROM #w WHERE state = 'L' AND reason_code IS NULL;

    -- D05: late arriving (information only)
    SELECT @d05 = COUNT(*) FROM #w WHERE state = 'L' AND DATEDIFF(DAY, prod_date, load_date) > 1;

    -- dimension lookups (machine = version valid on the production date)
    UPDATE w
    SET machine_key = ISNULL(m.machine_key, -1),
        line_code   = m.line_code
    FROM #w AS w
    OUTER APPLY (SELECT TOP (1) x.machine_key, x.line_code
                 FROM dwh.dim_machine AS x
                 WHERE x.machine_code = w.machine_code AND x.machine_key <> -1
                   AND w.prod_date >= x.valid_from AND w.prod_date < x.valid_to
                 ORDER BY x.valid_from DESC) AS m
    WHERE w.state = 'L';

    UPDATE w
    SET line_key   = ISNULL(l.line_key, -1),
        shift_key  = ISNULL(s.shift_key, -1),
        reason_key = ISNULL(r.stop_reason_key, -1)
    FROM #w AS w
    LEFT JOIN dwh.dim_line        AS l ON l.line_code   = w.line_code    AND l.line_key        <> -1
    LEFT JOIN dwh.dim_shift       AS s ON s.shift_code  = w.shift_code   AND s.shift_key       <> -1
    LEFT JOIN dwh.dim_stop_reason AS r ON r.reason_code = w.reason_code  AND r.stop_reason_key <> -1
    WHERE w.state = 'L';

    -- G01: failed lookups with a code present (the line only counts when the machine was found)
    SELECT @g01 = ISNULL(SUM(CASE WHEN machine_key = -1 THEN 1 ELSE 0 END
                           + CASE WHEN line_key    = -1 AND machine_key <> -1 THEN 1 ELSE 0 END
                           + CASE WHEN shift_key   = -1 THEN 1 ELSE 0 END
                           + CASE WHEN reason_key  = -1 AND reason_code IS NOT NULL THEN 1 ELSE 0 END), 0)
    FROM #w WHERE state = 'L';

    INSERT dwh.fact_downtime
        (date_key, line_key, machine_key, shift_key, stop_reason_key, source_event_id,
         stop_start, stop_end, duration_min, etl_batch_id, source_load_date)
    SELECT YEAR(prod_date) * 10000 + MONTH(prod_date) * 100 + DAY(prod_date),
           line_key, machine_key, shift_key, reason_key, event_id,
           stop_start, stop_end, duration, @etl_batch_id, load_date
    FROM #w
    WHERE state = 'L';
    SET @loaded = @@ROWCOUNT;

    INSERT etl.dq_rejected_rows (etl_batch_id, rule_code, source_table, source_key, row_payload)
    SELECT @etl_batch_id, reject_rule, 'raw_downtime_events', ISNULL(LEFT(record_raw, 50), ''), payload
    FROM #w WHERE state = 'R';

    EXEC etl.usp_log_dq @etl_batch_id, 'D06', @d06;
    EXEC etl.usp_log_dq @etl_batch_id, 'D01', @d01;
    EXEC etl.usp_log_dq @etl_batch_id, 'D02', @d02;
    EXEC etl.usp_log_dq @etl_batch_id, 'D03', @d03;
    EXEC etl.usp_log_dq @etl_batch_id, 'D04', @d04;
    EXEC etl.usp_log_dq @etl_batch_id, 'D05', @d05;
    EXEC etl.usp_log_dq @etl_batch_id, 'G01', @g01;     -- accumulates with the other fact loads of the batch

    INSERT etl.reconciliation (etl_batch_id, source_table, source_rows, duplicates_dropped, rejected_rows, loaded_rows)
    VALUES (@etl_batch_id, 'raw_downtime_events', @source_rows, @d01, @d03 + @d06, @loaded);

    IF EXISTS (SELECT 1 FROM etl.reconciliation
               WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_downtime_events' AND difference <> 0)
        THROW 50002, 'Reconciliation failed for raw_downtime_events: source rows <> duplicates + rejected + loaded.', 1;

    COMMIT TRANSACTION;
END;
GO

/* ======================================================================= fact_defect */
CREATE OR ALTER PROCEDURE etl.usp_load_fact_defect
    @etl_batch_id  INT,
    @load_after    DATE = NULL,
    @max_load_date DATE = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM etl.etl_batch WHERE etl_batch_id = @etl_batch_id)
        THROW 50001, 'Unknown etl_batch_id. Insert a row into etl.etl_batch first.', 1;
    IF EXISTS (SELECT 1 FROM etl.reconciliation WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_quality_defects')
        THROW 50003, 'raw_quality_defects was already loaded in this batch. Create a new batch.', 1;

    DECLARE @source_rows INT, @loaded INT = 0;
    DECLARE @q06 INT, @q01 INT, @q02 INT, @q05 INT, @q03 INT, @q04 INT, @g01 INT;

    BEGIN TRANSACTION;

    CREATE TABLE #w (
        w_id          INT IDENTITY(1,1) PRIMARY KEY,
        state         CHAR(1)       NOT NULL DEFAULT ('L'),
        reject_rule   VARCHAR(10)   NULL,
        record_raw    VARCHAR(100)  NULL,
        payload       NVARCHAR(1000) NULL,
        defect_id     INT           NULL,
        prod_date     DATE          NULL,
        load_date     DATE          NULL,
        machine_raw   VARCHAR(100)  NULL,
        shift_raw     VARCHAR(100)  NULL,
        defect_raw    VARCHAR(100)  NULL,
        qty           INT           NULL,
        machine_code  VARCHAR(100)  NULL,
        shift_code    VARCHAR(100)  NULL,
        defect_code   VARCHAR(100)  NULL,
        line_code     VARCHAR(100)  NULL,
        dirty_machine BIT           NOT NULL DEFAULT (0),
        date_key      INT           NULL,
        machine_key   INT           NULL,
        line_key      INT           NULL,
        shift_key     INT           NULL,
        type_key      INT           NULL,
        product_key   INT           NULL,
        no_production BIT           NOT NULL DEFAULT (0)
    );

    INSERT #w (record_raw, payload, defect_id, prod_date, load_date, machine_raw, shift_raw, defect_raw, qty)
    SELECT defect_id,
           LEFT(CONCAT(defect_id, '|', prod_date, '|', shift_code, '|', machine_code, '|', defect_code, '|',
                       defect_qty, '|', source_load_date), 1000),
           TRY_CAST(NULLIF(LTRIM(RTRIM(defect_id)), '') AS INT),
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(prod_date)), ''), 23),
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(source_load_date)), ''), 23),
           machine_code, shift_code, defect_code,
           TRY_CAST(NULLIF(LTRIM(RTRIM(defect_qty)), '') AS INT)
    FROM stg.raw_quality_defects
    WHERE @load_after IS NULL
       OR TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(source_load_date)), ''), 23) IS NULL
       OR TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(source_load_date)), ''), 23) > @load_after;

    SET @source_rows = @@ROWCOUNT;
    SELECT @max_load_date = MAX(load_date) FROM #w;

    -- Q06: key or date unusable
    UPDATE #w SET state = 'R', reject_rule = 'Q06'
    WHERE defect_id IS NULL OR prod_date IS NULL OR load_date IS NULL
       OR NOT EXISTS (SELECT 1 FROM dwh.dim_date AS d
                      WHERE d.date_key = YEAR(prod_date) * 10000 + MONTH(prod_date) * 100 + DAY(prod_date));
    SET @q06 = @@ROWCOUNT;

    -- Q01: duplicates
    UPDATE w SET state = 'D'
    FROM #w AS w
    JOIN (SELECT w_id, ROW_NUMBER() OVER (PARTITION BY defect_id ORDER BY load_date, w_id) AS rn
          FROM #w WHERE state = 'L') AS x ON x.w_id = w.w_id
    WHERE x.rn > 1;

    UPDATE w SET state = 'D'
    FROM #w AS w
    WHERE w.state = 'L'
      AND EXISTS (SELECT 1 FROM dwh.fact_defect AS f WHERE f.source_defect_id = w.defect_id);

    SELECT @q01 = COUNT(*) FROM #w WHERE state = 'D';

    -- Q02: standardize the machine code
    UPDATE w
    SET machine_code = CASE WHEN t.m0 LIKE 'M[0-9]' THEN 'M0' + RIGHT(t.m0, 1) ELSE t.m0 END,
        shift_code   = UPPER(REPLACE(LTRIM(RTRIM(w.shift_raw)), ' ', '')),
        defect_code  = UPPER(LTRIM(RTRIM(w.defect_raw)))
    FROM #w AS w
    CROSS APPLY (SELECT UPPER(LTRIM(RTRIM(REPLACE(w.machine_raw, '-', '')))) AS m0) AS t
    WHERE w.state = 'L';

    UPDATE #w
    SET dirty_machine = CASE WHEN machine_raw IS NULL THEN 0
                             WHEN machine_raw COLLATE Latin1_General_BIN2 <> machine_code COLLATE Latin1_General_BIN2
                               OR DATALENGTH(machine_raw) <> DATALENGTH(machine_code) THEN 1 ELSE 0 END
    WHERE state = 'L';
    SELECT @q02 = ISNULL(SUM(CAST(dirty_machine AS INT)), 0) FROM #w WHERE state = 'L';

    -- Q05: quantity missing or negative
    UPDATE #w SET state = 'R', reject_rule = 'Q05'
    WHERE state = 'L' AND (qty IS NULL OR qty < 0);
    SET @q05 = @@ROWCOUNT;

    -- Q04: late arriving (information only)
    SELECT @q04 = COUNT(*) FROM #w WHERE state = 'L' AND DATEDIFF(DAY, prod_date, load_date) > 1;

    -- dimension lookups
    UPDATE w
    SET machine_key = ISNULL(m.machine_key, -1),
        line_code   = m.line_code,
        date_key    = YEAR(w.prod_date) * 10000 + MONTH(w.prod_date) * 100 + DAY(w.prod_date)
    FROM #w AS w
    OUTER APPLY (SELECT TOP (1) x.machine_key, x.line_code
                 FROM dwh.dim_machine AS x
                 WHERE x.machine_code = w.machine_code AND x.machine_key <> -1
                   AND w.prod_date >= x.valid_from AND w.prod_date < x.valid_to
                 ORDER BY x.valid_from DESC) AS m
    WHERE w.state = 'L';

    UPDATE w
    SET line_key  = ISNULL(l.line_key, -1),
        shift_key = ISNULL(s.shift_key, -1),
        type_key  = ISNULL(t.defect_type_key, -1)
    FROM #w AS w
    LEFT JOIN dwh.dim_line        AS l ON l.line_code   = w.line_code   AND l.line_key         <> -1
    LEFT JOIN dwh.dim_shift       AS s ON s.shift_code  = w.shift_code  AND s.shift_key        <> -1
    LEFT JOIN dwh.dim_defect_type AS t ON t.defect_code = w.defect_code AND t.defect_type_key  <> -1
    WHERE w.state = 'L';

    -- Q03: product of the defect = product of the production row of the same day, machine and shift.
    -- No production row (for example because that row was rejected) -> product_key -1.
    UPDATE w
    SET product_key   = ISNULL(p.product_key, -1),
        no_production = CASE WHEN p.product_key IS NULL THEN 1 ELSE 0 END
    FROM #w AS w
    OUTER APPLY (SELECT TOP (1) f.product_key
                 FROM dwh.fact_production AS f
                 WHERE f.date_key = w.date_key AND f.machine_key = w.machine_key AND f.shift_key = w.shift_key
                 ORDER BY CASE WHEN f.product_key = -1 THEN 1 ELSE 0 END, f.production_key) AS p
    WHERE w.state = 'L';
    SELECT @q03 = COUNT(*) FROM #w WHERE state = 'L' AND no_production = 1;

    SELECT @g01 = ISNULL(SUM(CASE WHEN machine_key = -1 THEN 1 ELSE 0 END
                           + CASE WHEN line_key    = -1 AND machine_key <> -1 THEN 1 ELSE 0 END
                           + CASE WHEN shift_key   = -1 THEN 1 ELSE 0 END
                           + CASE WHEN type_key    = -1 THEN 1 ELSE 0 END), 0)
    FROM #w WHERE state = 'L';

    INSERT dwh.fact_defect
        (date_key, line_key, machine_key, shift_key, product_key, defect_type_key, source_defect_id,
         defect_qty, etl_batch_id, source_load_date)
    SELECT date_key, line_key, machine_key, shift_key, product_key, type_key, defect_id,
           qty, @etl_batch_id, load_date
    FROM #w
    WHERE state = 'L';
    SET @loaded = @@ROWCOUNT;

    INSERT etl.dq_rejected_rows (etl_batch_id, rule_code, source_table, source_key, row_payload)
    SELECT @etl_batch_id, reject_rule, 'raw_quality_defects', ISNULL(LEFT(record_raw, 50), ''), payload
    FROM #w WHERE state = 'R';

    EXEC etl.usp_log_dq @etl_batch_id, 'Q06', @q06;
    EXEC etl.usp_log_dq @etl_batch_id, 'Q01', @q01;
    EXEC etl.usp_log_dq @etl_batch_id, 'Q02', @q02;
    EXEC etl.usp_log_dq @etl_batch_id, 'Q03', @q03;
    EXEC etl.usp_log_dq @etl_batch_id, 'Q04', @q04;
    EXEC etl.usp_log_dq @etl_batch_id, 'Q05', @q05;
    EXEC etl.usp_log_dq @etl_batch_id, 'G01', @g01;

    INSERT etl.reconciliation (etl_batch_id, source_table, source_rows, duplicates_dropped, rejected_rows, loaded_rows)
    VALUES (@etl_batch_id, 'raw_quality_defects', @source_rows, @q01, @q05 + @q06, @loaded);

    IF EXISTS (SELECT 1 FROM etl.reconciliation
               WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_quality_defects' AND difference <> 0)
        THROW 50002, 'Reconciliation failed for raw_quality_defects: source rows <> duplicates + rejected + loaded.', 1;

    COMMIT TRANSACTION;
END;
GO
