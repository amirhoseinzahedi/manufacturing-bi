/*
  tests/test_ai4i.sql
  Manual tests for etl.usp_load_fact_machine_reading. Run the blocks one at a time, in order, and compare
  each result with the expected value in the comment.
  Prerequisites: 13_create_ai4i_objects.sql, 14_create_ai4i_proc.sql (and 09, which holds etl.usp_log_dq)
  executed, data/real/ai4i2020.csv downloaded (scripts/download_ai4i.py).
  The staging load of this file by SSIS comes in the next step. Until then block 0 loads it with BULK INSERT.
  BULK INSERT is run by the SQL Server SERVICE account: it needs read permission on the folder
  (error "Operating system error code 5" = no permission), see sql/05_load_staging_manual.sql.
  Block 0 and block 5 change data of the AI4I tables only. Do not commit your personal path.
*/
USE ManufacturingBI;
GO

/* TEST 0: staging load (edit the path first) ----------------------------------------------------- */
TRUNCATE TABLE stg.raw_ai4i;
BULK INSERT stg.raw_ai4i
FROM 'C:\path\to\manufacturing-bi\data\real\ai4i2020.csv'
WITH (FORMAT = 'CSV', FIRSTROW = 2, FIELDTERMINATOR = ',', ROWTERMINATOR = '0x0a', TABLOCK);

SELECT COUNT(*) AS staging_rows FROM stg.raw_ai4i;                      -- 10000
GO

/* TEST 1: first load ------------------------------------------------------------------------------- */
DECLARE @b1 INT;
INSERT etl.etl_batch (notes) VALUES (N'test: AI4I load');
SET @b1 = SCOPE_IDENTITY();
EXEC etl.usp_load_fact_machine_reading @etl_batch_id = @b1;

SELECT l.rule_code, l.row_count, x.expected, CASE WHEN l.row_count = x.expected THEN 1 ELSE 0 END AS ok
FROM etl.dq_log AS l
JOIN (VALUES ('A02', 0), ('A01', 0), ('A03', 27)) AS x (rule_code, expected) ON x.rule_code = l.rule_code
WHERE l.etl_batch_id = @b1
ORDER BY l.rule_code;                                  -- 3 rows, ok = 1 everywhere

SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b1 AND source_table = 'raw_ai4i';
                                                       -- 10000, 0, 0, 10000, 0
GO

/* TEST 2: content (the numbers come from the profile printed by scripts/download_ai4i.py) -------------- */
SELECT COUNT(*)                                          AS readings,            -- 10000
       SUM(CAST(machine_failure AS INT))                 AS failures,            -- 339
       SUM(CASE WHEN failure_mode_count > 0 THEN 1 ELSE 0 END) AS with_a_mode,   -- 348
       SUM(CASE WHEN (machine_failure = 1 AND failure_mode_count = 0)
                  OR (machine_failure = 0 AND failure_mode_count > 0) THEN 1 ELSE 0 END) AS label_mismatch   -- 27
FROM dwh.fact_machine_reading;

SELECT t.type_code, COUNT(*) AS n                        -- H 1003, L 6000, M 2997
FROM dwh.fact_machine_reading AS f
JOIN dwh.dim_product_type AS t ON t.product_type_key = f.product_type_key
GROUP BY t.type_code ORDER BY t.type_code;

SELECT SUM(CASE WHEN machine_failure = 1 AND failure_mode_count = 0 THEN 1 ELSE 0 END) AS failure_without_mode,  -- 9 (derived: 348 - 339 = 9 more rows with a mode)
       SUM(CASE WHEN machine_failure = 0 AND failure_mode_count > 0 THEN 1 ELSE 0 END) AS mode_without_failure   -- 18
FROM dwh.fact_machine_reading;
GO

/* TEST 3: a second load changes nothing (new batch) ------------------------------------------------------ */
DECLARE @b2 INT;
INSERT etl.etl_batch (notes) VALUES (N'test: AI4I second load');
SET @b2 = SCOPE_IDENTITY();
EXEC etl.usp_load_fact_machine_reading @etl_batch_id = @b2;

SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b2 AND source_table = 'raw_ai4i';
                                                       -- 10000, 10000, 0, 0, 0
SELECT COUNT(*) AS readings FROM dwh.fact_machine_reading;   -- 10000
GO

/* TEST 4: bad rows are rejected, not loaded (rolled back at the end) -------------------------------------- */
BEGIN TRANSACTION;
    DELETE FROM dwh.fact_machine_reading;
    UPDATE stg.raw_ai4i SET [type] = 'X' WHERE udi IN ('1', '2', '3');   -- 3 rows with an unknown type
    UPDATE stg.raw_ai4i SET torque = 'abc' WHERE udi = '10';    -- not a number
    UPDATE stg.raw_ai4i SET twf = '2' WHERE udi = '20';         -- flag is not 0 or 1
    INSERT stg.raw_ai4i SELECT TOP (2) * FROM stg.raw_ai4i WHERE udi IN ('30', '31');   -- 2 exact duplicates

    DECLARE @b3 INT;
    INSERT etl.etl_batch (notes) VALUES (N'test: AI4I bad rows');
    SET @b3 = SCOPE_IDENTITY();
    EXEC etl.usp_load_fact_machine_reading @etl_batch_id = @b3;

    SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
    FROM etl.reconciliation WHERE etl_batch_id = @b3;  -- 10002, 2, 5, 9995, 0
    SELECT rule_code, COUNT(*) AS n FROM etl.dq_rejected_rows
    WHERE etl_batch_id = @b3 GROUP BY rule_code;       -- A02, 5
ROLLBACK TRANSACTION;
GO

/* TEST 5: the same batch cannot be used twice (expected error 50003) ----------------------------------------- */
DECLARE @b4 INT = (SELECT MAX(etl_batch_id) FROM etl.etl_batch);
EXEC etl.usp_load_fact_machine_reading @etl_batch_id = @b4;   -- Msg 50003 ... Create a new batch.
GO
