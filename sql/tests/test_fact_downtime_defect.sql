/*
  tests/test_fact_downtime_defect.sql
  Manual tests for etl.usp_load_fact_downtime and etl.usp_load_fact_defect.
  Run the blocks one at a time, in order, and compare each result with the expected value in the comment.
  Prerequisites: stg.raw_downtime_events (58,320 rows) and stg.raw_quality_defects (122,918 rows) loaded,
  dimensions loaded, dwh.fact_production loaded (21,916 rows), 10_create_fact_downtime_defect_procs.sql
  executed, dwh.fact_downtime and dwh.fact_defect EMPTY.
  For a fresh run:  DELETE FROM dwh.fact_defect;  DELETE FROM dwh.fact_downtime;
*/
USE ManufacturingBI;
GO

/* TEST 0: preconditions ---------------------------------------------------------------------- */
SELECT (SELECT COUNT(*) FROM stg.raw_downtime_events) AS stg_downtime,      -- 58320
       (SELECT COUNT(*) FROM stg.raw_quality_defects) AS stg_defects,       -- 122918
       (SELECT COUNT(*) FROM dwh.fact_production)     AS fact_production,   -- 21916
       (SELECT COUNT(*) FROM dwh.fact_downtime)       AS fact_downtime,     -- 0
       (SELECT COUNT(*) FROM dwh.fact_defect)         AS fact_defect;       -- 0
GO

/* TEST 1: fact_downtime, first load ------------------------------------------------------------ */
DECLARE @b1 INT;
INSERT etl.etl_batch (notes) VALUES (N'test: fact_downtime full load');
SET @b1 = SCOPE_IDENTITY();
EXEC etl.usp_load_fact_downtime @etl_batch_id = @b1;

SELECT l.rule_code, l.row_count, x.expected, CASE WHEN l.row_count = x.expected THEN 1 ELSE 0 END AS ok
FROM etl.dq_log AS l
JOIN (VALUES ('D06', 0), ('D01', 290), ('D02', 1161), ('D03', 0), ('D04', 464), ('D05', 580), ('G01', 0))
     AS x (rule_code, expected) ON x.rule_code = l.rule_code
WHERE l.etl_batch_id = @b1
ORDER BY l.rule_code;                                  -- 7 rows, ok = 1 everywhere

SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b1 AND source_table = 'raw_downtime_events';
                                                       -- 58320, 290, 0, 58030, 0
GO

/* TEST 2: content of fact_downtime ---------------------------------------------------------------- */
SELECT COUNT(*)                              AS fact_rows,        -- 58030
       SUM(CAST(duration_min AS BIGINT))     AS sum_duration,     -- 1292762
       SUM(CASE WHEN stop_reason_key = -1 THEN 1 ELSE 0 END) AS unknown_reason,   -- 464
       SUM(CASE WHEN machine_key = -1 THEN 1 ELSE 0 END)     AS unknown_machine,  -- 0
       SUM(CASE WHEN line_key    = -1 THEN 1 ELSE 0 END)     AS unknown_line,     -- 0
       SUM(CASE WHEN shift_key   = -1 THEN 1 ELSE 0 END)     AS unknown_shift     -- 0
FROM dwh.fact_downtime;
GO

/* TEST 3: fact_defect, first load -------------------------------------------------------------- */
DECLARE @b2 INT;
INSERT etl.etl_batch (notes) VALUES (N'test: fact_defect full load');
SET @b2 = SCOPE_IDENTITY();
EXEC etl.usp_load_fact_defect @etl_batch_id = @b2;

SELECT l.rule_code, l.row_count, x.expected, CASE WHEN l.row_count = x.expected THEN 1 ELSE 0 END AS ok
FROM etl.dq_log AS l
JOIN (VALUES ('Q06', 0), ('Q01', 368), ('Q02', 2451), ('Q03', 238), ('Q04', 1225), ('Q05', 0), ('G01', 0))
     AS x (rule_code, expected) ON x.rule_code = l.rule_code
WHERE l.etl_batch_id = @b2
ORDER BY l.rule_code;                                  -- 7 rows, ok = 1 everywhere

SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b2 AND source_table = 'raw_quality_defects';
                                                       -- 122918, 368, 0, 122550, 0
GO

/* TEST 4: content of fact_defect ------------------------------------------------------------------ */
SELECT COUNT(*)                          AS fact_rows,          -- 122550
       SUM(CAST(defect_qty AS BIGINT))   AS sum_qty,            -- 267089
       SUM(CASE WHEN product_key = -1 THEN 1 ELSE 0 END) AS unknown_product,      -- 620 (238 no production row + 382 production row without product)
       SUM(CASE WHEN product_key = -1 THEN CAST(defect_qty AS BIGINT) ELSE 0 END) AS qty_unknown_product,  -- 1328
       SUM(CASE WHEN machine_key = -1 OR line_key = -1 OR shift_key = -1 OR defect_type_key = -1 THEN 1 ELSE 0 END) AS other_unknown   -- 0
FROM dwh.fact_defect;

-- defects of a production row must carry that row's product
SELECT COUNT(*) AS mismatches                                                        -- 0
FROM dwh.fact_defect AS d
JOIN dwh.fact_production AS p
  ON p.date_key = d.date_key AND p.machine_key = d.machine_key AND p.shift_key = d.shift_key
WHERE d.product_key <> p.product_key;
GO

/* TEST 5: a second full load in a new batch loads nothing (idempotent) ---------------------------- */
DECLARE @b3 INT, @b4 INT;
INSERT etl.etl_batch (notes) VALUES (N'test: fact_downtime second load');
SET @b3 = SCOPE_IDENTITY();
EXEC etl.usp_load_fact_downtime @etl_batch_id = @b3;
INSERT etl.etl_batch (notes) VALUES (N'test: fact_defect second load');
SET @b4 = SCOPE_IDENTITY();
EXEC etl.usp_load_fact_defect @etl_batch_id = @b4;

SELECT source_table, source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id IN (@b3, @b4) ORDER BY source_table;
                                                       -- raw_downtime_events 58320, 58320, 0, 0, 0
                                                       -- raw_quality_defects 122918, 122918, 0, 0, 0
SELECT (SELECT COUNT(*) FROM dwh.fact_downtime) AS fact_downtime,   -- still 58030
       (SELECT COUNT(*) FROM dwh.fact_defect)   AS fact_defect;     -- still 122550
GO

/* TEST 6: incremental load, nothing in scope ---------------------------------------------------------- */
DECLARE @b5 INT, @max DATE;
SELECT @max = MAX(TRY_CONVERT(DATE, source_load_date, 23)) FROM stg.raw_downtime_events;
INSERT etl.etl_batch (notes) VALUES (N'test: fact_downtime incremental, empty scope');
SET @b5 = SCOPE_IDENTITY();
EXEC etl.usp_load_fact_downtime @etl_batch_id = @b5, @load_after = @max;

SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b5;      -- 0, 0, 0, 0, 0
GO

/* TEST 7: the same batch cannot be used twice (expected error 50003) ----------------------------------- */
DECLARE @b6 INT = (SELECT MAX(etl_batch_id) FROM etl.etl_batch);
EXEC etl.usp_load_fact_downtime @etl_batch_id = @b6;   -- Msg 50003 ... Create a new batch.
GO
