/*
  09_create_fact_production_proc.sql
  Loads dwh.fact_production from stg.raw_production, applying rules P01-P09 and G01
  (docs/etl_rules.md). Run after 07_create_etl_control.sql and 08_create_dimension_procs.sql.

  etl.usp_log_dq               adds a row count to etl.dq_log (accumulates inside one batch)
  etl.usp_load_fact_production the load itself, one transaction

  Rules of use
    * The dimensions must be loaded first (etl.usp_load_dimensions).
    * Create the batch row first (INSERT etl.etl_batch ...) and pass its id.
    * One execution per batch and per source table. A second run needs a new batch.
    * @load_after: only staging rows with source_load_date AFTER this date are read (incremental).
      NULL = read everything. Re-reading rows that are already loaded is harmless: they are
      dropped as duplicates (P01) because source_record_id is already in the fact table.
    * @max_load_date (OUTPUT): the highest source_load_date seen; the master procedure stores it
      as the watermark of the batch.

  Safe to run more than once (CREATE OR ALTER, rule P09 inserted only if missing).
*/
USE ManufacturingBI;
GO

/* ------------------------------------------------------------- new rule P09 */
INSERT etl.dq_rule (rule_code, source_table, rule_name, action, description)
SELECT 'P09', 'raw_production', 'UNPARSABLE_KEY_OR_DATE', 'REJECTED',
       N'record_id, prod_date or source_load_date is not valid, or prod_date is not in dim_date'
WHERE NOT EXISTS (SELECT 1 FROM etl.dq_rule WHERE rule_code = 'P09');
GO

/* ------------------------------------------------------------ helper: log a rule */
CREATE OR ALTER PROCEDURE etl.usp_log_dq
    @etl_batch_id INT,
    @rule_code    VARCHAR(10),
    @row_count    INT
AS
BEGIN
    SET NOCOUNT ON;

    UPDATE etl.dq_log
    SET row_count = row_count + @row_count, logged_at = SYSDATETIME()
    WHERE etl_batch_id = @etl_batch_id AND rule_code = @rule_code;

    IF @@ROWCOUNT = 0
        INSERT etl.dq_log (etl_batch_id, rule_code, row_count)
        VALUES (@etl_batch_id, @rule_code, @row_count);
END;
GO

/* ------------------------------------------------------------ fact_production load */
CREATE OR ALTER PROCEDURE etl.usp_load_fact_production
    @etl_batch_id  INT,
    @load_after    DATE = NULL,
    @max_load_date DATE = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- any error rolls the whole load back

    IF NOT EXISTS (SELECT 1 FROM etl.etl_batch WHERE etl_batch_id = @etl_batch_id)
        THROW 50001, 'Unknown etl_batch_id. Insert a row into etl.etl_batch first.', 1;
    IF EXISTS (SELECT 1 FROM etl.reconciliation WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_production')
        THROW 50003, 'raw_production was already loaded in this batch. Create a new batch.', 1;

    DECLARE @source_rows INT, @loaded INT = 0;
    DECLARE @p09 INT, @p01 INT, @p02 INT, @p03 INT, @p04 INT, @p05 INT, @p06 INT, @p07 INT = 0, @p08 INT, @g01 INT;

    BEGIN TRANSACTION;

    /* ---- working table: one row per staging row in scope, values converted to real types ---- */
    CREATE TABLE #w (
        w_id         INT IDENTITY(1,1) PRIMARY KEY,
        state        CHAR(1)      NOT NULL DEFAULT ('L'),   -- L = to load, D = duplicate, R = rejected
        reject_rule  VARCHAR(10)  NULL,
        record_raw   VARCHAR(100) NULL,
        payload      NVARCHAR(1000) NULL,
        record_id    INT          NULL,
        prod_date    DATE         NULL,
        load_date    DATE         NULL,
        machine_raw  VARCHAR(100) NULL,
        shift_raw    VARCHAR(100) NULL,
        line_raw     VARCHAR(100) NULL,
        product_raw  VARCHAR(100) NULL,
        planned      INT          NULL,
        run_min      INT          NULL,
        cycle_sec    INT          NULL,
        total_cnt    INT          NULL,
        good_cnt     INT          NULL,
        scrap_cnt    INT          NULL,
        machine_code VARCHAR(100)  NULL,
        shift_code   VARCHAR(100)  NULL,
        product_code VARCHAR(100)  NULL,
        line_code    VARCHAR(100)  NULL,
        dirty_machine BIT         NOT NULL DEFAULT (0),
        dirty_shift   BIT         NOT NULL DEFAULT (0),
        machine_key  INT          NULL,
        line_key     INT          NULL,
        shift_key    INT          NULL,
        product_key  INT          NULL
    );

    -- NULLIF(...,'') matters: TRY_CAST('' AS INT) returns 0, not NULL.
    INSERT #w (record_raw, payload, record_id, prod_date, load_date, machine_raw, shift_raw, line_raw, product_raw,
               planned, run_min, cycle_sec, total_cnt, good_cnt, scrap_cnt)
    SELECT record_id,
           LEFT(CONCAT(record_id, '|', prod_date, '|', machine_code, '|', shift_code, '|', line_code, '|', product_code, '|',
                       planned_minutes, '|', run_minutes, '|', ideal_cycle_sec, '|', total_count, '|', good_count, '|',
                       scrap_count, '|', source_load_date), 1000),
           TRY_CAST(NULLIF(LTRIM(RTRIM(record_id)), '') AS INT),
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(prod_date)), ''), 23),
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(source_load_date)), ''), 23),
           machine_code, shift_code, line_code, product_code,
           TRY_CAST(NULLIF(LTRIM(RTRIM(planned_minutes)), '') AS INT),
           TRY_CAST(NULLIF(LTRIM(RTRIM(run_minutes)), '')     AS INT),
           TRY_CAST(NULLIF(LTRIM(RTRIM(ideal_cycle_sec)), '') AS INT),
           TRY_CAST(NULLIF(LTRIM(RTRIM(total_count)), '')     AS INT),
           TRY_CAST(NULLIF(LTRIM(RTRIM(good_count)), '')      AS INT),
           TRY_CAST(NULLIF(LTRIM(RTRIM(scrap_count)), '')     AS INT)
    FROM stg.raw_production
    WHERE @load_after IS NULL
       OR TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(source_load_date)), ''), 23) IS NULL    -- unparsable: P09 will quarantine it
       OR TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(source_load_date)), ''), 23) > @load_after;

    SET @source_rows = @@ROWCOUNT;
    SELECT @max_load_date = MAX(load_date) FROM #w;

    /* ---- P09: key or date unusable (checked first, nothing else can be trusted for these rows) ---- */
    UPDATE #w SET state = 'R', reject_rule = 'P09'
    WHERE record_id IS NULL OR prod_date IS NULL OR load_date IS NULL
       OR NOT EXISTS (SELECT 1 FROM dwh.dim_date AS d
                      WHERE d.date_key = YEAR(prod_date) * 10000 + MONTH(prod_date) * 100 + DAY(prod_date));
    SET @p09 = @@ROWCOUNT;

    /* ---- P01: duplicates. Keep the first copy (earliest load date, then file order),
            and drop rows whose record_id is already in the fact table from an earlier batch ---- */
    UPDATE w SET state = 'D'
    FROM #w AS w
    JOIN (SELECT w_id, ROW_NUMBER() OVER (PARTITION BY record_id ORDER BY load_date, w_id) AS rn
          FROM #w WHERE state = 'L') AS x ON x.w_id = w.w_id
    WHERE x.rn > 1;

    UPDATE w SET state = 'D'
    FROM #w AS w
    WHERE w.state = 'L'
      AND EXISTS (SELECT 1 FROM dwh.fact_production AS f WHERE f.source_record_id = w.record_id);

    SELECT @p01 = COUNT(*) FROM #w WHERE state = 'D';

    /* ---- P02 / P03: standardize machine and shift codes -------------------------------------------
       Dirty = the cleaned value differs from the raw one. The comparison is binary (BIN2) AND on
       DATALENGTH, because "=" in SQL Server ignores trailing spaces and the default collation
       ignores case. */
    UPDATE w
    SET machine_code = CASE WHEN t.m0 LIKE 'M[0-9]' THEN 'M0' + RIGHT(t.m0, 1) ELSE t.m0 END,
        shift_code   = t.s
    FROM #w AS w
    CROSS APPLY (SELECT UPPER(LTRIM(RTRIM(REPLACE(w.machine_raw, '-', '')))) AS m0,
                        UPPER(REPLACE(LTRIM(RTRIM(w.shift_raw)), ' ', ''))   AS s) AS t
    WHERE w.state = 'L';

    UPDATE #w
    SET dirty_machine = CASE WHEN machine_raw IS NULL THEN 0
                             WHEN machine_raw COLLATE Latin1_General_BIN2 <> machine_code COLLATE Latin1_General_BIN2
                               OR DATALENGTH(machine_raw) <> DATALENGTH(machine_code) THEN 1 ELSE 0 END,
        dirty_shift   = CASE WHEN shift_raw IS NULL THEN 0
                             WHEN shift_raw COLLATE Latin1_General_BIN2 <> shift_code COLLATE Latin1_General_BIN2
                               OR DATALENGTH(shift_raw) <> DATALENGTH(shift_code) THEN 1 ELSE 0 END
    WHERE state = 'L';

    SELECT @p02 = ISNULL(SUM(CAST(dirty_machine AS INT)), 0),
           @p03 = ISNULL(SUM(CAST(dirty_shift   AS INT)), 0)
    FROM #w WHERE state = 'L';

    /* ---- P04: counts invalid (a missing or non-numeric count counts as invalid) ---- */
    UPDATE #w SET state = 'R', reject_rule = 'P04'
    WHERE state = 'L'
      AND (total_cnt IS NULL OR good_cnt IS NULL OR scrap_cnt IS NULL
           OR total_cnt < 0 OR good_cnt < 0 OR scrap_cnt < 0
           OR good_cnt + scrap_cnt <> total_cnt);
    SET @p04 = @@ROWCOUNT;

    /* ---- P05: minutes invalid ---- */
    UPDATE #w SET state = 'R', reject_rule = 'P05'
    WHERE state = 'L'
      AND (planned IS NULL OR run_min IS NULL OR planned <= 0 OR run_min < 0 OR run_min > planned);
    SET @p05 = @@ROWCOUNT;

    /* ---- P06: product code missing -> product_key -1 (resolved in the lookup step) ---- */
    UPDATE #w SET product_code = UPPER(LTRIM(RTRIM(product_raw))) WHERE state = 'L';
    UPDATE #w SET product_code = NULL WHERE state = 'L' AND product_code = '';
    SELECT @p06 = COUNT(*) FROM #w WHERE state = 'L' AND product_code IS NULL;

    /* ---- P07: cycle time <= 0 -> master value of the product, NULL if there is none ---- */
    UPDATE w SET cycle_sec = CASE WHEN p.ideal_cycle_sec > 0 THEN p.ideal_cycle_sec ELSE NULL END
    FROM #w AS w
    LEFT JOIN dwh.dim_product AS p ON p.product_code = w.product_code AND p.product_key <> -1
    WHERE w.state = 'L' AND w.cycle_sec <= 0;
    SET @p07 = @@ROWCOUNT;

    /* ---- P08: late arriving (information only, the row keeps its production date) ---- */
    SELECT @p08 = COUNT(*) FROM #w WHERE state = 'L' AND DATEDIFF(DAY, prod_date, load_date) > 1;

    /* ---- dimension lookups. No match -> key -1 (G01). Machine is SCD Type 2: use the version
            that was valid on the production date. ---- */
    UPDATE w
    SET machine_key = ISNULL(m.machine_key, -1),
        line_code   = COALESCE(m.line_code, UPPER(LTRIM(RTRIM(w.line_raw))))
    FROM #w AS w
    OUTER APPLY (SELECT TOP (1) x.machine_key, x.line_code
                 FROM dwh.dim_machine AS x
                 WHERE x.machine_code = w.machine_code AND x.machine_key <> -1
                   AND w.prod_date >= x.valid_from AND w.prod_date < x.valid_to
                 ORDER BY x.valid_from DESC) AS m
    WHERE w.state = 'L';

    UPDATE w
    SET line_key    = ISNULL(l.line_key, -1),
        shift_key   = ISNULL(s.shift_key, -1),
        product_key = ISNULL(p.product_key, -1)
    FROM #w AS w
    LEFT JOIN dwh.dim_line    AS l ON l.line_code    = w.line_code    AND l.line_key    <> -1
    LEFT JOIN dwh.dim_shift   AS s ON s.shift_code   = w.shift_code   AND s.shift_key   <> -1
    LEFT JOIN dwh.dim_product AS p ON p.product_code = w.product_code AND p.product_key <> -1
    WHERE w.state = 'L';

    -- G01 = lookups that failed although a code was present (an empty product is P06, not G01)
    SELECT @g01 = ISNULL(SUM(CASE WHEN machine_key = -1 THEN 1 ELSE 0 END
                           + CASE WHEN line_key    = -1 THEN 1 ELSE 0 END
                           + CASE WHEN shift_key   = -1 THEN 1 ELSE 0 END
                           + CASE WHEN product_key = -1 AND product_code IS NOT NULL THEN 1 ELSE 0 END), 0)
    FROM #w WHERE state = 'L';

    /* ---- insert into the fact table (computed columns are not listed) ---- */
    INSERT dwh.fact_production
        (date_key, line_key, machine_key, shift_key, product_key, source_record_id,
         planned_minutes, run_minutes, ideal_cycle_sec, total_count, good_count, scrap_count,
         etl_batch_id, source_load_date)
    SELECT YEAR(prod_date) * 10000 + MONTH(prod_date) * 100 + DAY(prod_date),
           line_key, machine_key, shift_key, product_key, record_id,
           planned, run_min, cycle_sec, total_cnt, good_cnt, scrap_cnt,
           @etl_batch_id, load_date
    FROM #w
    WHERE state = 'L';
    SET @loaded = @@ROWCOUNT;

    /* ---- quarantine ---- */
    INSERT etl.dq_rejected_rows (etl_batch_id, rule_code, source_table, source_key, row_payload)
    SELECT @etl_batch_id, reject_rule, 'raw_production', ISNULL(LEFT(record_raw, 50), ''), payload
    FROM #w
    WHERE state = 'R';

    /* ---- data-quality log (all rules, zeros included) ---- */
    EXEC etl.usp_log_dq @etl_batch_id, 'P09', @p09;
    EXEC etl.usp_log_dq @etl_batch_id, 'P01', @p01;
    EXEC etl.usp_log_dq @etl_batch_id, 'P02', @p02;
    EXEC etl.usp_log_dq @etl_batch_id, 'P03', @p03;
    EXEC etl.usp_log_dq @etl_batch_id, 'P04', @p04;
    EXEC etl.usp_log_dq @etl_batch_id, 'P05', @p05;
    EXEC etl.usp_log_dq @etl_batch_id, 'P06', @p06;
    EXEC etl.usp_log_dq @etl_batch_id, 'P07', @p07;
    EXEC etl.usp_log_dq @etl_batch_id, 'P08', @p08;
    EXEC etl.usp_log_dq @etl_batch_id, 'G01', @g01;

    /* ---- reconciliation: source = duplicates + rejected + loaded ---- */
    INSERT etl.reconciliation (etl_batch_id, source_table, source_rows, duplicates_dropped, rejected_rows, loaded_rows)
    VALUES (@etl_batch_id, 'raw_production', @source_rows, @p01, @p04 + @p05 + @p09, @loaded);

    IF EXISTS (SELECT 1 FROM etl.reconciliation
               WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_production' AND difference <> 0)
        THROW 50002, 'Reconciliation failed for raw_production: source rows <> duplicates + rejected + loaded.', 1;

    COMMIT TRANSACTION;
END;
GO
