/*
  tests/test_run_etl.sql
  Manual tests for etl.usp_run_etl. Run the blocks one at a time, in order, and compare each result
  with the expected value in the comment.
  Prerequisites: ALL staging tables loaded (reference files, production, downtime, defects, sales and
  stg.raw_ai4i), files 08 to 14 executed.
  Block 0 EMPTIES the five fact tables (the dimensions stay): it is a test, run it only on this database.
*/
USE ManufacturingBI;
GO

/* TEST 0: start from empty facts --------------------------------------------------------------- */
DELETE FROM dwh.fact_sales;
DELETE FROM dwh.fact_defect;
DELETE FROM dwh.fact_downtime;
DELETE FROM dwh.fact_production;
DELETE FROM dwh.fact_machine_reading;
GO

/* TEST 1: full load ------------------------------------------------------------------------------ */
DECLARE @b INT;
EXEC etl.usp_run_etl @mode = 'Full', @etl_batch_id = @b OUTPUT;
-- result set, 5 rows, status Succeeded, watermark 2026-11-30, difference 0 everywhere:
--   raw_ai4i             10000  0     0    10000
--   raw_downtime_events  58320  290   0    58030
--   raw_production       22070  110   44   21916
--   raw_quality_defects  122918 368   0    122550
--   raw_sales_orders     7125   21    7    7097

SELECT status, watermark_date, finished_at FROM etl.etl_batch WHERE etl_batch_id = @b;   -- Succeeded, 2026-11-30, not NULL
SELECT (SELECT COUNT(*) FROM dwh.fact_production) AS fact_production,   -- 21916
       (SELECT COUNT(*) FROM dwh.fact_downtime)   AS fact_downtime,     -- 58030
       (SELECT COUNT(*) FROM dwh.fact_defect)     AS fact_defect,       -- 122550
       (SELECT COUNT(*) FROM dwh.fact_sales)      AS fact_sales,        -- 7097
       (SELECT COUNT(*) FROM dwh.fact_machine_reading) AS fact_machine_reading;   -- 10000

-- G01 accumulated over the four loads
SELECT row_count AS g01 FROM etl.dq_log WHERE etl_batch_id = @b AND rule_code = 'G01';   -- 0
GO

/* TEST 2: incremental run right after: only the overlap day is read, nothing new is loaded --------- */
DECLARE @b INT;
EXEC etl.usp_run_etl @mode = 'Incremental', @etl_batch_id = @b OUTPUT;
-- Succeeded; difference 0 everywhere; loaded_rows: production 0, downtime 0, defects 0, sales 13
-- (source_rows: production 75, downtime 207, defects 435, sales 13)
-- AI4I is read completely on every run: source_rows 10000, duplicates_dropped 10000, loaded_rows 0

SELECT row_count AS updated_orders FROM etl.dq_log WHERE etl_batch_id = @b AND rule_code = 'S05';   -- 0
SELECT (SELECT COUNT(*) FROM dwh.fact_production) AS fact_production,   -- 21916 (unchanged)
       (SELECT COUNT(*) FROM dwh.fact_downtime)   AS fact_downtime,     -- 58030
       (SELECT COUNT(*) FROM dwh.fact_defect)     AS fact_defect,       -- 122550
       (SELECT COUNT(*) FROM dwh.fact_sales)      AS fact_sales;        -- 7097
GO

/* TEST 3: a failing run rolls everything back and is marked Failed ----------------------------------- */
-- Preparation: remove the 13 sales rows of the overlap day, then add a constraint that every insert violates.
DELETE FROM dwh.fact_sales WHERE source_load_date = '2026-11-30';
SELECT COUNT(*) AS fact_sales_before FROM dwh.fact_sales;                        -- 7084
ALTER TABLE dwh.fact_sales WITH NOCHECK ADD CONSTRAINT CK_tmp_force_failure CHECK (qty_ordered < 0);
GO
DECLARE @b INT;
BEGIN TRY
    EXEC etl.usp_run_etl @mode = 'Incremental', @show_summary = 0, @etl_batch_id = @b OUTPUT;
END TRY
BEGIN CATCH
    SELECT ERROR_NUMBER() AS error_number, ERROR_MESSAGE() AS error_message;   -- 547, conflict with CK_tmp_force_failure
END CATCH;

SELECT @b = MAX(etl_batch_id) FROM etl.etl_batch;
SELECT status, watermark_date, notes FROM etl.etl_batch WHERE etl_batch_id = @b;
                                                       -- Failed, NULL, notes end with the error text
SELECT (SELECT COUNT(*) FROM etl.dq_log WHERE etl_batch_id = @b)          AS dq_log_rows,   -- 0 (rolled back)
       (SELECT COUNT(*) FROM etl.reconciliation WHERE etl_batch_id = @b)  AS recon_rows,    -- 0 (rolled back)
       (SELECT COUNT(*) FROM dwh.fact_sales)                               AS fact_sales;    -- 7084 (nothing was inserted)
GO
ALTER TABLE dwh.fact_sales DROP CONSTRAINT CK_tmp_force_failure;
GO

/* TEST 4: the next incremental run recovers (it starts from the last SUCCESSFUL batch) ------------------- */
DECLARE @b INT;
EXEC etl.usp_run_etl @mode = 'Incremental', @etl_batch_id = @b OUTPUT;
-- Succeeded; sales: source_rows 13, loaded_rows 13, difference 0
SELECT COUNT(*) AS fact_sales FROM dwh.fact_sales;     -- 7097 again
SELECT watermark_date FROM etl.etl_batch WHERE etl_batch_id = @b;   -- 2026-11-30
GO

/* TEST 5: a full run on a loaded warehouse changes nothing; look at the monitoring view -------------------- */
DECLARE @b INT;
EXEC etl.usp_run_etl @mode = 'Full', @show_summary = 0, @etl_batch_id = @b OUTPUT;
SELECT (SELECT COUNT(*) FROM dwh.fact_production) AS fact_production,   -- 21916
       (SELECT COUNT(*) FROM dwh.fact_downtime)   AS fact_downtime,     -- 58030
       (SELECT COUNT(*) FROM dwh.fact_defect)     AS fact_defect,       -- 122550
       (SELECT COUNT(*) FROM dwh.fact_sales)      AS fact_sales;        -- 7097

SELECT etl_batch_id, status, source_table, source_rows, loaded_rows, difference
FROM etl.vw_batch_summary ORDER BY etl_batch_id DESC, source_table;   -- newest batch first; difference 0; the Failed batch has one row with NULLs
GO

/* TEST 6: wrong mode (expected error 50020) ---------------------------------------------------------------- */
EXEC etl.usp_run_etl @mode = 'Sometimes';              -- Msg 50020 ... Mode must be Full or Incremental.
GO
