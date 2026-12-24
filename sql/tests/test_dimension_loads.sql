/*
  tests/test_dimension_loads.sql
  Manual tests for the dimension load procedures. Run the batches one at a time and compare each
  result with the expected value in the comment.
  Prerequisites: staging tables loaded (SSIS packages Load_Stg_Reference), 08_create_dimension_procs.sql executed.
  Tests 3 and 4 change data inside a transaction and ROLLBACK at the end, so nothing stays modified.
*/
USE ManufacturingBI;
GO

/* TEST 1: first load. Every count includes the Unknown member (key -1). ------------------------ */
EXEC etl.usp_load_dimensions;

SELECT N'dim_line'        AS dimension, COUNT(*) AS n,  5 AS expected FROM dwh.dim_line        UNION ALL
SELECT N'dim_machine',                  COUNT(*), 13               FROM dwh.dim_machine       UNION ALL
SELECT N'dim_shift',                    COUNT(*),  4               FROM dwh.dim_shift         UNION ALL
SELECT N'dim_product',                  COUNT(*),  9               FROM dwh.dim_product       UNION ALL
SELECT N'dim_customer',                 COUNT(*), 16               FROM dwh.dim_customer      UNION ALL
SELECT N'dim_stop_reason',              COUNT(*), 12               FROM dwh.dim_stop_reason   UNION ALL
SELECT N'dim_defect_type',              COUNT(*),  9               FROM dwh.dim_defect_type;
GO

/* TEST 2: content checks --------------------------------------------------------------------- */
SELECT SUM(CAST(is_failure AS INT)) AS failure_reasons FROM dwh.dim_stop_reason;          -- 3 (R03, R04, R11)
SELECT COUNT(*) AS machines_loaded_with_default_validity
FROM dwh.dim_machine
WHERE machine_key <> -1 AND valid_from = '1900-01-01' AND valid_to = '9999-12-31' AND is_current = 1;  -- 12
SELECT COUNT(*) AS unknown_rows_untouched
FROM dwh.dim_machine WHERE machine_key = -1 AND machine_code = 'UNKNOWN';                 -- 1
GO

/* TEST 3: running it again changes nothing (idempotent) ------------------------------------------- */
EXEC etl.usp_load_dimensions;

SELECT (SELECT COUNT(*) FROM dwh.dim_machine) AS machine_rows,                            -- 13
       (SELECT COUNT(*) FROM dwh.dim_product) AS product_rows;                            -- 9
GO

/* TEST 4: Type 1 change overwrites the value (rolled back at the end) ----------------------------- */
BEGIN TRANSACTION;
    UPDATE stg.ref_products SET product_name = 'Bracket S v2' WHERE product_code = 'P01';
    EXEC etl.usp_load_dim_product;
    SELECT product_code, product_name FROM dwh.dim_product WHERE product_code = 'P01';    -- Bracket S v2
    SELECT COUNT(*) AS product_rows FROM dwh.dim_product;                                 -- 9 (no new row)
ROLLBACK TRANSACTION;
GO

/* TEST 5: Type 2 change keeps history (rolled back at the end) ------------------------------------ */
BEGIN TRANSACTION;
    UPDATE stg.ref_machines SET line_code = 'L1' WHERE machine_code = 'M07';   -- M07 moves from L3 to L1
    EXEC etl.usp_load_dim_machine @effective_date = '2026-06-01';
    SELECT machine_key, machine_code, line_code, valid_from, valid_to, is_current
    FROM dwh.dim_machine WHERE machine_code = 'M07' ORDER BY valid_from;
    -- row 1: L3, 1900-01-01, 2026-06-01, is_current 0
    -- row 2: L1, 2026-06-01, 9999-12-31, is_current 1
    SELECT machine_key AS key_valid_on_2026_05_31 FROM dwh.dim_machine
    WHERE machine_code = 'M07' AND valid_from <= '2026-05-31' AND '2026-05-31' < valid_to;  -- the OLD key (L3)
    SELECT machine_key AS key_valid_on_2026_06_01 FROM dwh.dim_machine
    WHERE machine_code = 'M07' AND valid_from <= '2026-06-01' AND '2026-06-01' < valid_to;  -- the NEW key (L1)
ROLLBACK TRANSACTION;
GO

/* TEST 6: integrity of the history ---------------------------------------------------------------- */
SELECT COUNT(*) AS machines_without_exactly_one_current_row                               -- 0
FROM (SELECT machine_code FROM dwh.dim_machine WHERE machine_key <> -1
      GROUP BY machine_code HAVING SUM(CAST(is_current AS INT)) <> 1) AS x;

SELECT COUNT(*) AS overlapping_versions                                                  -- 0
FROM dwh.dim_machine AS a
JOIN dwh.dim_machine AS b
  ON a.machine_code = b.machine_code AND a.machine_key < b.machine_key
 AND a.valid_from < b.valid_to AND b.valid_from < a.valid_to;
GO
