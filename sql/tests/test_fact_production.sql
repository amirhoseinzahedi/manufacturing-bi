/*
  tests/test_fact_production.sql
  Manual tests for etl.usp_load_fact_production. Run the blocks one at a time, in order, and compare
  each result with the expected value in the comment (the column "ok" must be 1).
  Prerequisites: stg.raw_production loaded by SSIS (22,070 rows), dimensions loaded
  (EXEC etl.usp_load_dimensions), 09_create_fact_production_proc.sql executed,
  dwh.fact_production EMPTY. For a fresh run:  DELETE FROM dwh.fact_production;
*/
USE ManufacturingBI;
GO

/* TEST 0: preconditions --------------------------------------------------------------------- */
SELECT (SELECT COUNT(*) FROM stg.raw_production)  AS staging_rows,        -- 22070
       (SELECT COUNT(*) FROM dwh.fact_production) AS fact_rows_before;    -- 0
GO

/* TEST 1: first load (full) ----------------------------------------------------------------- */
DECLARE @b1 INT, @max DATE;
INSERT etl.etl_batch (notes) VALUES (N'test: fact_production full load');
SET @b1 = SCOPE_IDENTITY();

EXEC etl.usp_load_fact_production @etl_batch_id = @b1, @load_after = NULL, @max_load_date = @max OUTPUT;

SELECT @b1 AS etl_batch_id, @max AS max_load_date;

-- rule counts of this batch
SELECT l.rule_code, l.row_count,
       CASE l.rule_code WHEN 'P09' THEN 0 WHEN 'P01' THEN 110 WHEN 'P02' THEN 439 WHEN 'P03' THEN 66
                        WHEN 'P04' THEN 22 WHEN 'P05' THEN 22 WHEN 'P06' THEN 66 WHEN 'P07' THEN 11
                        WHEN 'P08' THEN 220 WHEN 'G01' THEN 0 END AS expected,
       CASE WHEN l.row_count = CASE l.rule_code WHEN 'P09' THEN 0 WHEN 'P01' THEN 110 WHEN 'P02' THEN 439
                        WHEN 'P03' THEN 66 WHEN 'P04' THEN 22 WHEN 'P05' THEN 22 WHEN 'P06' THEN 66
                        WHEN 'P07' THEN 11 WHEN 'P08' THEN 220 WHEN 'G01' THEN 0 END THEN 1 ELSE 0 END AS ok
FROM etl.dq_log AS l
WHERE l.etl_batch_id = @b1
ORDER BY l.rule_code;                                  -- 10 rows, ok = 1 everywhere

-- reconciliation
SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b1 AND source_table = 'raw_production';
                                                       -- 22070, 110, 44, 21916, 0

SELECT COUNT(*) AS quarantined,                        -- 44
       SUM(CASE WHEN rule_code = 'P04' THEN 1 ELSE 0 END) AS p04,   -- 22
       SUM(CASE WHEN rule_code = 'P05' THEN 1 ELSE 0 END) AS p05    -- 22
FROM etl.dq_rejected_rows WHERE etl_batch_id = @b1 AND source_table = 'raw_production';
GO

/* TEST 2: content of the fact table -------------------------------------------------------- */
SELECT COUNT(*)                          AS fact_rows,       -- 21916
       SUM(CAST(total_count AS BIGINT))  AS sum_total,       -- 13623597
       SUM(CAST(good_count  AS BIGINT))  AS sum_good,        -- 13357027
       SUM(CAST(scrap_count AS BIGINT))  AS sum_scrap,       -- 266570
       SUM(CAST(run_minutes AS BIGINT))  AS sum_run,         -- 8572267
       SUM(CAST(planned_minutes AS BIGINT)) AS sum_planned   -- 9862200
FROM dwh.fact_production;

SELECT SUM(CASE WHEN product_key = -1 THEN 1 ELSE 0 END) AS unknown_product,    -- 66
       SUM(CASE WHEN machine_key = -1 THEN 1 ELSE 0 END) AS unknown_machine,    -- 0
       SUM(CASE WHEN line_key    = -1 THEN 1 ELSE 0 END) AS unknown_line,       -- 0
       SUM(CASE WHEN shift_key   = -1 THEN 1 ELSE 0 END) AS unknown_shift,      -- 0
       SUM(CASE WHEN ideal_cycle_sec IS NULL THEN 1 ELSE 0 END) AS null_cycle   -- 0
FROM dwh.fact_production;

SELECT COUNT(DISTINCT source_record_id) AS distinct_source_ids FROM dwh.fact_production;   -- 21916
GO

/* TEST 3: a second FULL load in a new batch loads nothing (idempotent) ----------------------- */
DECLARE @b2 INT;
INSERT etl.etl_batch (notes) VALUES (N'test: fact_production second full load');
SET @b2 = SCOPE_IDENTITY();

EXEC etl.usp_load_fact_production @etl_batch_id = @b2;

SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b2 AND source_table = 'raw_production';
                                                       -- 22070, 22026, 44, 0, 0
SELECT COUNT(*) AS fact_rows FROM dwh.fact_production; -- still 21916
GO

/* TEST 4: incremental load. With @load_after = the highest load date, nothing is in scope ----- */
DECLARE @b3 INT, @max DATE;
SELECT @max = MAX(TRY_CONVERT(DATE, source_load_date, 23)) FROM stg.raw_production;   -- highest load date in the source
INSERT etl.etl_batch (notes) VALUES (N'test: fact_production incremental, empty scope');
SET @b3 = SCOPE_IDENTITY();

EXEC etl.usp_load_fact_production @etl_batch_id = @b3, @load_after = @max;

SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b3 AND source_table = 'raw_production';
                                                       -- 0, 0, 0, 0, 0
GO

/* TEST 5: the same batch cannot be used twice (expected error 50003) ------------------------- */
DECLARE @b4 INT = (SELECT MAX(etl_batch_id) FROM etl.etl_batch);
EXEC etl.usp_load_fact_production @etl_batch_id = @b4;   -- Msg 50003 ... Create a new batch.
GO

/* TEST 6: unknown batch id (expected error 50001) -------------------------------------------- */
EXEC etl.usp_load_fact_production @etl_batch_id = -999;  -- Msg 50001 ... Unknown etl_batch_id.
GO
