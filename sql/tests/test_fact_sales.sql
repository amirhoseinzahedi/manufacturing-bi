/*
  tests/test_fact_sales.sql
  Manual tests for etl.usp_load_fact_sales. Run the blocks one at a time, in order, and compare each
  result with the expected value in the comment (the column "ok" must be 1).
  Prerequisites: stg.raw_sales_orders loaded (7,125 rows), dimensions loaded, 11_create_fact_sales_proc.sql
  executed, dwh.fact_sales EMPTY. For a fresh run:  DELETE FROM dwh.fact_sales;
  Test 4 changes data inside a transaction and ROLLBACKs, so nothing stays modified.
*/
USE ManufacturingBI;
GO

/* TEST 0: preconditions --------------------------------------------------------------------- */
SELECT (SELECT COUNT(*) FROM stg.raw_sales_orders) AS staging_rows,     -- 7125
       (SELECT COUNT(*) FROM dwh.fact_sales)       AS fact_rows_before; -- 0
GO

/* TEST 1: first load ------------------------------------------------------------------------- */
DECLARE @b1 INT;
INSERT etl.etl_batch (notes) VALUES (N'test: fact_sales full load');
SET @b1 = SCOPE_IDENTITY();
EXEC etl.usp_load_fact_sales @etl_batch_id = @b1;

SELECT l.rule_code, l.row_count, x.expected, CASE WHEN l.row_count = x.expected THEN 1 ELSE 0 END AS ok
FROM etl.dq_log AS l
JOIN (VALUES ('S04', 0), ('S01', 21), ('S02', 14), ('S03', 7), ('S05', 0), ('G01', 0))
     AS x (rule_code, expected) ON x.rule_code = l.rule_code
WHERE l.etl_batch_id = @b1
ORDER BY l.rule_code;                                  -- 6 rows, ok = 1 everywhere

SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b1 AND source_table = 'raw_sales_orders';
                                                       -- 7125, 21, 7, 7097, 0
GO

/* TEST 2: content of fact_sales ---------------------------------------------------------------- */
SELECT COUNT(*)              AS fact_rows,             -- 7097
       SUM(order_amount)     AS sum_order_amount,      -- 118966052.00
       SUM(delivered_amount) AS sum_delivered_amount,  -- 114013756.00
       SUM(CAST(qty_ordered AS BIGINT))   AS sum_qty_ordered,    -- 12457150
       SUM(CAST(qty_delivered AS BIGINT)) AS sum_qty_delivered   -- 11945950
FROM dwh.fact_sales;

SELECT order_status, COUNT(*) AS n                     -- Cancelled 139, Delivered 6876, Open 82
FROM dwh.fact_sales GROUP BY order_status ORDER BY order_status;

SELECT SUM(CASE WHEN is_on_time = 1 THEN 1 ELSE 0 END)    AS on_time,          -- 6361
       SUM(CASE WHEN is_on_time = 0 THEN 1 ELSE 0 END)    AS late,             -- 515
       SUM(CASE WHEN is_on_time IS NULL THEN 1 ELSE 0 END) AS not_delivered,   -- 221
       SUM(days_late)                                     AS sum_days_late,    -- -4564
       SUM(CASE WHEN delivery_date_key = -1 THEN 1 ELSE 0 END) AS no_delivery_date,   -- 221
       SUM(CASE WHEN customer_key = -1 THEN 1 ELSE 0 END) AS unknown_customer,        -- 14
       SUM(CASE WHEN product_key = -1 OR line_key = -1 THEN 1 ELSE 0 END) AS other_unknown   -- 0
FROM dwh.fact_sales;
GO

/* TEST 3: a second full load in a new batch changes nothing (idempotent) ------------------------ */
DECLARE @b2 INT;
INSERT etl.etl_batch (notes) VALUES (N'test: fact_sales second load');
SET @b2 = SCOPE_IDENTITY();
EXEC etl.usp_load_fact_sales @etl_batch_id = @b2;

SELECT source_rows, duplicates_dropped, rejected_rows, loaded_rows, difference
FROM etl.reconciliation WHERE etl_batch_id = @b2 AND source_table = 'raw_sales_orders';
                                                       -- 7125, 21, 7, 7097, 0
SELECT row_count AS updated_orders FROM etl.dq_log WHERE etl_batch_id = @b2 AND rule_code = 'S05';   -- 0
SELECT COUNT(*) AS fact_rows, SUM(CASE WHEN etl_batch_id = @b2 THEN 1 ELSE 0 END) AS rows_touched_by_batch2
FROM dwh.fact_sales;                                   -- 7097, 0
GO

/* TEST 4: an Open order is delivered: the MERGE updates it (rolled back at the end) -------------- */
BEGIN TRANSACTION;
    DECLARE @id VARCHAR(100) = (SELECT TOP (1) order_id FROM stg.raw_sales_orders WHERE order_status = 'Open' ORDER BY order_id);
    SELECT order_status, delivery_date_key, qty_delivered, is_on_time, days_late
    FROM dwh.fact_sales WHERE source_order_id = @id;   -- Open, -1, 0, NULL, NULL

    UPDATE stg.raw_sales_orders
    SET order_status = 'Delivered', delivery_date = promised_date, qty_delivered = qty_ordered,
        last_updated_date = '2026-12-01'
    WHERE order_id = @id;

    DECLARE @b3 INT;
    INSERT etl.etl_batch (notes) VALUES (N'test: fact_sales incremental update');
    SET @b3 = SCOPE_IDENTITY();
    EXEC etl.usp_load_fact_sales @etl_batch_id = @b3, @load_after = '2026-11-30';

    SELECT source_rows, loaded_rows, difference
    FROM etl.reconciliation WHERE etl_batch_id = @b3;  -- 1, 1, 0
    SELECT row_count AS updated_orders FROM etl.dq_log WHERE etl_batch_id = @b3 AND rule_code = 'S05';   -- 1
    SELECT order_status, delivery_date_key, qty_delivered, is_on_time, days_late, etl_batch_id
    FROM dwh.fact_sales WHERE source_order_id = @id;   -- Delivered, a real date key (not -1), = qty_ordered, 1, 0, batch @b3
    SELECT COUNT(*) AS fact_rows FROM dwh.fact_sales;  -- 7097 (updated, not inserted)
ROLLBACK TRANSACTION;
GO

/* TEST 5: the same batch cannot be used twice (expected error 50003) ------------------------------- */
DECLARE @b4 INT = (SELECT MAX(etl_batch_id) FROM etl.etl_batch);
EXEC etl.usp_load_fact_sales @etl_batch_id = @b4;      -- Msg 50003 ... Create a new batch.
GO
