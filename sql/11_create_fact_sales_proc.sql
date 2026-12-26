/*
  11_create_fact_sales_proc.sql
  Loads dwh.fact_sales from stg.raw_sales_orders (rules S01-S05 and G01 of docs/etl_rules.md).
  Run after 09_create_fact_production_proc.sql (it uses etl.usp_log_dq).

  fact_sales is an accumulating snapshot: one row per order, UPDATED when the order changes
  (Open -> Delivered or Cancelled). That is why this load uses MERGE and the others use INSERT.

  Differences from the other fact loads
    * The incremental column is last_updated_date (the source has no load date). It is stored in
      fact_sales.source_load_date. @load_after filters on it.
    * An order that is already in the fact table is NOT a duplicate: it is compared with the new
      version and updated if a business value changed (rule S05 counts these updates).
    * Duplicates (S01) are copies of the same order inside the data being loaded: the latest
      version (highest last_updated_date, then last in the file) is kept.
    * Reconciliation: loaded_rows = rows that went into the MERGE (inserted + updated + unchanged).

  Same rules of use as the other loads: batch row first, one execution per batch.
  Safe to run more than once.
*/
USE ManufacturingBI;
GO

/* ------------------------------------------------------------- new rules S04, S05 */
INSERT etl.dq_rule (rule_code, source_table, rule_name, action, description)
SELECT v.rule_code, v.source_table, v.rule_name, v.action, v.description
FROM (VALUES
    ('S04', 'raw_sales_orders', 'INVALID_ORDER_ROW', 'REJECTED',
     N'order_id missing, a date invalid or not in dim_date, unknown status, or quantity or price missing or invalid'),
    ('S05', 'raw_sales_orders', 'ORDER_UPDATED',     'INFO',
     N'Order already in fact_sales and a business value changed: the row was updated')
) AS v (rule_code, source_table, rule_name, action, description)
WHERE NOT EXISTS (SELECT 1 FROM etl.dq_rule AS r WHERE r.rule_code = v.rule_code);
GO

CREATE OR ALTER PROCEDURE etl.usp_load_fact_sales
    @etl_batch_id  INT,
    @load_after    DATE = NULL,
    @max_load_date DATE = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM etl.etl_batch WHERE etl_batch_id = @etl_batch_id)
        THROW 50001, 'Unknown etl_batch_id. Insert a row into etl.etl_batch first.', 1;
    IF EXISTS (SELECT 1 FROM etl.reconciliation WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_sales_orders')
        THROW 50003, 'raw_sales_orders was already loaded in this batch. Create a new batch.', 1;

    DECLARE @source_rows INT, @processed INT = 0, @inserted INT = 0, @updated INT = 0;
    DECLARE @s04 INT, @s01 INT, @s02 INT, @s03 INT, @g01 INT;
    DECLARE @act TABLE (act NVARCHAR(10) NOT NULL);

    BEGIN TRANSACTION;

    CREATE TABLE #w (
        w_id          INT IDENTITY(1,1) PRIMARY KEY,
        state         CHAR(1)       NOT NULL DEFAULT ('L'),   -- L = to load, D = duplicate, R = rejected
        reject_rule   VARCHAR(10)   NULL,
        record_raw    VARCHAR(100)  NULL,
        payload       NVARCHAR(1000) NULL,
        order_id      VARCHAR(100)  NULL,
        customer_code VARCHAR(100)  NULL,
        product_code  VARCHAR(100)  NULL,
        order_date    DATE          NULL,
        promised_date DATE          NULL,
        delivery_date DATE          NULL,
        delivery_bad  BIT           NOT NULL DEFAULT (0),     -- delivery date present but not a valid date
        qty_ordered   INT           NULL,
        qty_delivered INT           NULL,
        unit_price    DECIMAL(10,2) NULL,
        status        VARCHAR(20)   NULL,
        last_upd      DATE          NULL,
        order_date_key    INT       NULL,
        promised_date_key INT       NULL,
        delivery_date_key INT       NULL,
        customer_key  INT           NULL,
        product_key   INT           NULL,
        line_key      INT           NULL,
        days_late     INT           NULL,
        is_on_time    BIT           NULL
    );

    INSERT #w (record_raw, payload, order_id, customer_code, product_code, order_date, promised_date, delivery_date,
               delivery_bad, qty_ordered, qty_delivered, unit_price, status, last_upd)
    SELECT order_id,
           LEFT(CONCAT(order_id, '|', customer_code, '|', product_code, '|', order_date, '|', promised_date, '|',
                       delivery_date, '|', qty_ordered, '|', qty_delivered, '|', unit_price, '|', order_status, '|',
                       last_updated_date), 1000),
           NULLIF(UPPER(LTRIM(RTRIM(order_id))), ''),
           NULLIF(UPPER(LTRIM(RTRIM(customer_code))), ''),
           NULLIF(UPPER(LTRIM(RTRIM(product_code))), ''),
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(order_date)), ''), 23),
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(promised_date)), ''), 23),
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(delivery_date)), ''), 23),
           CASE WHEN NULLIF(LTRIM(RTRIM(delivery_date)), '') IS NOT NULL
                 AND TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(delivery_date)), ''), 23) IS NULL THEN 1 ELSE 0 END,
           TRY_CAST(NULLIF(LTRIM(RTRIM(qty_ordered)), '')   AS INT),
           TRY_CAST(NULLIF(LTRIM(RTRIM(qty_delivered)), '') AS INT),
           TRY_CAST(NULLIF(LTRIM(RTRIM(unit_price)), '')    AS DECIMAL(10,2)),
           CASE UPPER(LTRIM(RTRIM(order_status)))
                WHEN 'OPEN' THEN 'Open' WHEN 'DELIVERED' THEN 'Delivered' WHEN 'CANCELLED' THEN 'Cancelled' END,
           TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(last_updated_date)), ''), 23)
    FROM stg.raw_sales_orders
    WHERE @load_after IS NULL
       OR TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(last_updated_date)), ''), 23) IS NULL
       OR TRY_CONVERT(DATE, NULLIF(LTRIM(RTRIM(last_updated_date)), ''), 23) > @load_after;

    SET @source_rows = @@ROWCOUNT;
    SELECT @max_load_date = MAX(last_upd) FROM #w;

    -- S04: the row cannot be trusted (checked first)
    UPDATE #w SET state = 'R', reject_rule = 'S04'
    WHERE order_id IS NULL OR LEN(order_id) > 20
       OR order_date IS NULL OR promised_date IS NULL OR last_upd IS NULL OR delivery_bad = 1
       OR status IS NULL
       OR qty_ordered IS NULL OR qty_ordered <= 0 OR qty_delivered IS NULL
       OR unit_price IS NULL OR unit_price < 0
       OR NOT EXISTS (SELECT 1 FROM dwh.dim_date AS d WHERE d.date_key = YEAR(order_date)    * 10000 + MONTH(order_date)    * 100 + DAY(order_date))
       OR NOT EXISTS (SELECT 1 FROM dwh.dim_date AS d WHERE d.date_key = YEAR(promised_date) * 10000 + MONTH(promised_date) * 100 + DAY(promised_date))
       OR (delivery_date IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dwh.dim_date AS d WHERE d.date_key = YEAR(delivery_date) * 10000 + MONTH(delivery_date) * 100 + DAY(delivery_date)));
    SET @s04 = @@ROWCOUNT;

    -- S01: copies of the same order in this load. Keep the latest version.
    UPDATE w SET state = 'D'
    FROM #w AS w
    JOIN (SELECT w_id, ROW_NUMBER() OVER (PARTITION BY order_id ORDER BY last_upd DESC, w_id DESC) AS rn
          FROM #w WHERE state = 'L') AS x ON x.w_id = w.w_id
    WHERE x.rn > 1;
    SELECT @s01 = COUNT(*) FROM #w WHERE state = 'D';

    -- S02: customer code empty -> customer_key -1 (customer_code is NULL after cleaning)
    SELECT @s02 = COUNT(*) FROM #w WHERE state = 'L' AND customer_code IS NULL;

    -- S03: negative delivered quantity
    UPDATE #w SET state = 'R', reject_rule = 'S03'
    WHERE state = 'L' AND qty_delivered < 0;
    SET @s03 = @@ROWCOUNT;

    -- dimension lookups. The line of an order is the line of its product.
    UPDATE w
    SET customer_key = ISNULL(c.customer_key, -1),
        product_key  = ISNULL(p.product_key, -1),
        line_key     = ISNULL(l.line_key, -1),
        order_date_key    = YEAR(w.order_date)    * 10000 + MONTH(w.order_date)    * 100 + DAY(w.order_date),
        promised_date_key = YEAR(w.promised_date) * 10000 + MONTH(w.promised_date) * 100 + DAY(w.promised_date),
        delivery_date_key = CASE WHEN w.delivery_date IS NULL THEN -1
                                 ELSE YEAR(w.delivery_date) * 10000 + MONTH(w.delivery_date) * 100 + DAY(w.delivery_date) END,
        days_late  = CASE WHEN w.delivery_date IS NULL THEN NULL ELSE DATEDIFF(DAY, w.promised_date, w.delivery_date) END,
        is_on_time = CASE WHEN w.delivery_date IS NULL THEN NULL
                          WHEN w.delivery_date <= w.promised_date THEN 1 ELSE 0 END
    FROM #w AS w
    LEFT JOIN dwh.dim_customer AS c ON c.customer_code = w.customer_code AND c.customer_key <> -1
    LEFT JOIN dwh.dim_product  AS p ON p.product_code  = w.product_code  AND p.product_key  <> -1
    LEFT JOIN dwh.dim_line     AS l ON l.line_code     = p.line_code     AND l.line_key     <> -1
    WHERE w.state = 'L';

    SELECT @g01 = ISNULL(SUM(CASE WHEN customer_key = -1 AND customer_code IS NOT NULL THEN 1 ELSE 0 END
                           + CASE WHEN product_key  = -1 THEN 1 ELSE 0 END
                           + CASE WHEN line_key     = -1 AND product_key <> -1 THEN 1 ELSE 0 END), 0)
    FROM #w WHERE state = 'L';

    SELECT @processed = COUNT(*) FROM #w WHERE state = 'L';

    /* ---- MERGE: insert new orders, update orders whose business values changed ---- */
    MERGE dwh.fact_sales AS t
    USING (SELECT order_id, order_date_key, promised_date_key, delivery_date_key, line_key, customer_key, product_key,
                  status, qty_ordered, qty_delivered, unit_price, days_late, is_on_time, last_upd
           FROM #w WHERE state = 'L') AS s
       ON t.source_order_id = s.order_id
    WHEN MATCHED AND EXISTS (SELECT s.order_date_key, s.promised_date_key, s.delivery_date_key, s.line_key, s.customer_key,
                                    s.product_key, s.status, s.qty_ordered, s.qty_delivered, s.unit_price, s.days_late, s.is_on_time
                             EXCEPT
                             SELECT t.order_date_key, t.promised_date_key, t.delivery_date_key, t.line_key, t.customer_key,
                                    t.product_key, t.order_status, t.qty_ordered, t.qty_delivered, t.unit_price, t.days_late, t.is_on_time)
        THEN UPDATE SET order_date_key = s.order_date_key, promised_date_key = s.promised_date_key,
                        delivery_date_key = s.delivery_date_key, line_key = s.line_key, customer_key = s.customer_key,
                        product_key = s.product_key, order_status = s.status, qty_ordered = s.qty_ordered,
                        qty_delivered = s.qty_delivered, unit_price = s.unit_price, days_late = s.days_late,
                        is_on_time = s.is_on_time, etl_batch_id = @etl_batch_id, source_load_date = s.last_upd
    WHEN NOT MATCHED BY TARGET
        THEN INSERT (order_date_key, promised_date_key, delivery_date_key, line_key, customer_key, product_key,
                     source_order_id, order_status, qty_ordered, qty_delivered, unit_price, days_late, is_on_time,
                     etl_batch_id, source_load_date)
             VALUES (s.order_date_key, s.promised_date_key, s.delivery_date_key, s.line_key, s.customer_key, s.product_key,
                     s.order_id, s.status, s.qty_ordered, s.qty_delivered, s.unit_price, s.days_late, s.is_on_time,
                     @etl_batch_id, s.last_upd)
    OUTPUT $action INTO @act;

    SELECT @inserted = COUNT(*) FROM @act WHERE act = 'INSERT';
    SELECT @updated  = COUNT(*) FROM @act WHERE act = 'UPDATE';

    INSERT etl.dq_rejected_rows (etl_batch_id, rule_code, source_table, source_key, row_payload)
    SELECT @etl_batch_id, reject_rule, 'raw_sales_orders', ISNULL(LEFT(record_raw, 50), ''), payload
    FROM #w WHERE state = 'R';

    EXEC etl.usp_log_dq @etl_batch_id, 'S04', @s04;
    EXEC etl.usp_log_dq @etl_batch_id, 'S01', @s01;
    EXEC etl.usp_log_dq @etl_batch_id, 'S02', @s02;
    EXEC etl.usp_log_dq @etl_batch_id, 'S03', @s03;
    EXEC etl.usp_log_dq @etl_batch_id, 'S05', @updated;
    EXEC etl.usp_log_dq @etl_batch_id, 'G01', @g01;

    INSERT etl.reconciliation (etl_batch_id, source_table, source_rows, duplicates_dropped, rejected_rows, loaded_rows)
    VALUES (@etl_batch_id, 'raw_sales_orders', @source_rows, @s01, @s03 + @s04, @processed);

    IF EXISTS (SELECT 1 FROM etl.reconciliation
               WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_sales_orders' AND difference <> 0)
        THROW 50002, 'Reconciliation failed for raw_sales_orders: source rows <> duplicates + rejected + loaded.', 1;

    COMMIT TRANSACTION;
END;
GO
