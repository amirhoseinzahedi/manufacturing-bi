/*
  14_create_ai4i_proc.sql
  Loads dwh.fact_machine_reading from stg.raw_ai4i (rules A01 to A03).
  Run after 13_create_ai4i_objects.sql and 09_create_fact_production_proc.sql (it uses etl.usp_log_dq).

  The file is a static public dataset, so there is no watermark: every run reads the whole staging
  table. Rows already loaded are dropped as duplicates (A01), so a second run changes nothing.
  Same rules of use as the plant loads: batch row first, one execution per batch.

  A03 is information only. The dataset has rows where the label "Machine failure" disagrees with
  the five failure-mode flags. They are real rows of the source, so they are loaded unchanged and
  counted, never "fixed". Analysts must know about them (docs/public_data.md).

  Safe to run more than once.
*/
USE ManufacturingBI;
GO

CREATE OR ALTER PROCEDURE etl.usp_load_fact_machine_reading
    @etl_batch_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM etl.etl_batch WHERE etl_batch_id = @etl_batch_id)
        THROW 50001, 'Unknown etl_batch_id. Insert a row into etl.etl_batch first.', 1;
    IF EXISTS (SELECT 1 FROM etl.reconciliation WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_ai4i')
        THROW 50003, 'raw_ai4i was already loaded in this batch. Create a new batch.', 1;

    DECLARE @source_rows INT, @loaded INT = 0, @a01 INT, @a02 INT, @a03 INT;

    BEGIN TRANSACTION;

    CREATE TABLE #w (
        w_id        INT IDENTITY(1,1) PRIMARY KEY,
        state       CHAR(1)        NOT NULL DEFAULT ('L'),   -- L = to load, D = duplicate, R = rejected
        reject_rule VARCHAR(10)    NULL,
        record_raw  VARCHAR(100)   NULL,
        payload     NVARCHAR(1000) NULL,
        udi         INT            NULL,
        product_id  VARCHAR(100)   NULL,
        type_code   VARCHAR(100)   NULL,
        air_t       DECIMAL(6,1)   NULL,
        proc_t      DECIMAL(6,1)   NULL,
        speed       INT            NULL,
        torque      DECIMAL(6,1)   NULL,
        wear        INT            NULL,
        failure     TINYINT        NULL,
        twf         TINYINT        NULL,
        hdf         TINYINT        NULL,
        pwf         TINYINT        NULL,
        osf         TINYINT        NULL,
        rnf         TINYINT        NULL,
        type_key    INT            NULL
    );

    /* The file may end its lines with CR+LF, and BULK INSERT or SSIS can leave a CR in the last
       column. So every field is stripped of CR, LF and spaces first (NULLIF avoids TRY_CAST('') = 0). */
    INSERT #w (record_raw, payload, udi, product_id, type_code, air_t, proc_t, speed, torque, wear,
               failure, twf, hdf, pwf, osf, rnf)
    SELECT s.udi,
           LEFT(CONCAT(s.udi, '|', s.product_id, '|', s.[type], '|', s.air_temperature, '|', s.process_temperature, '|',
                       s.rotational_speed, '|', s.torque, '|', s.tool_wear, '|', s.machine_failure, '|',
                       s.twf, '|', s.hdf, '|', s.pwf, '|', s.osf, '|', s.rnf), 1000),
           TRY_CAST(c.c_udi AS INT), c.c_product_id, UPPER(c.c_type),
           TRY_CAST(c.c_air AS DECIMAL(6,1)), TRY_CAST(c.c_proc AS DECIMAL(6,1)), TRY_CAST(c.c_speed AS INT),
           TRY_CAST(c.c_torque AS DECIMAL(6,1)), TRY_CAST(c.c_wear AS INT),
           TRY_CAST(c.c_mf AS TINYINT), TRY_CAST(c.c_twf AS TINYINT), TRY_CAST(c.c_hdf AS TINYINT),
           TRY_CAST(c.c_pwf AS TINYINT), TRY_CAST(c.c_osf AS TINYINT), TRY_CAST(c.c_rnf AS TINYINT)
    FROM stg.raw_ai4i AS s
    CROSS APPLY (SELECT
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.udi, CHAR(13), ''), CHAR(10), ''))), '') AS c_udi,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.product_id, CHAR(13), ''), CHAR(10), ''))), '') AS c_product_id,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.[type], CHAR(13), ''), CHAR(10), ''))), '') AS c_type,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.air_temperature, CHAR(13), ''), CHAR(10), ''))), '') AS c_air,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.process_temperature, CHAR(13), ''), CHAR(10), ''))), '') AS c_proc,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.rotational_speed, CHAR(13), ''), CHAR(10), ''))), '') AS c_speed,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.torque, CHAR(13), ''), CHAR(10), ''))), '') AS c_torque,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.tool_wear, CHAR(13), ''), CHAR(10), ''))), '') AS c_wear,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.machine_failure, CHAR(13), ''), CHAR(10), ''))), '') AS c_mf,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.twf, CHAR(13), ''), CHAR(10), ''))), '') AS c_twf,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.hdf, CHAR(13), ''), CHAR(10), ''))), '') AS c_hdf,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.pwf, CHAR(13), ''), CHAR(10), ''))), '') AS c_pwf,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.osf, CHAR(13), ''), CHAR(10), ''))), '') AS c_osf,
        NULLIF(LTRIM(RTRIM(REPLACE(REPLACE(s.rnf, CHAR(13), ''), CHAR(10), ''))), '') AS c_rnf
    ) AS c;

    SET @source_rows = @@ROWCOUNT;

    -- A02: a value is missing, not a number or outside what the table allows (checked first)
    UPDATE #w SET state = 'R', reject_rule = 'A02'
    WHERE udi IS NULL OR product_id IS NULL OR LEN(product_id) > 20
       OR type_code NOT IN ('L', 'M', 'H') OR type_code IS NULL
       OR air_t IS NULL OR proc_t IS NULL OR speed IS NULL OR torque IS NULL OR wear IS NULL
       OR air_t <= 0 OR proc_t <= 0 OR speed <= 0 OR torque < 0 OR wear < 0
       OR failure IS NULL OR twf IS NULL OR hdf IS NULL OR pwf IS NULL OR osf IS NULL OR rnf IS NULL
       OR failure NOT IN (0, 1) OR twf NOT IN (0, 1) OR hdf NOT IN (0, 1)
       OR pwf NOT IN (0, 1) OR osf NOT IN (0, 1) OR rnf NOT IN (0, 1);
    SET @a02 = @@ROWCOUNT;

    -- A01: duplicates (first copy wins; UDIs already in the fact table are duplicates too)
    UPDATE w SET state = 'D'
    FROM #w AS w
    JOIN (SELECT w_id, ROW_NUMBER() OVER (PARTITION BY udi ORDER BY w_id) AS rn
          FROM #w WHERE state = 'L') AS x ON x.w_id = w.w_id
    WHERE x.rn > 1;

    UPDATE w SET state = 'D'
    FROM #w AS w
    WHERE w.state = 'L'
      AND EXISTS (SELECT 1 FROM dwh.fact_machine_reading AS f WHERE f.source_udi = w.udi);

    SELECT @a01 = COUNT(*) FROM #w WHERE state = 'D';

    -- A03: label and failure modes disagree (information only)
    SELECT @a03 = COUNT(*) FROM #w
    WHERE state = 'L'
      AND ((failure = 1 AND twf + hdf + pwf + osf + rnf = 0) OR (failure = 0 AND twf + hdf + pwf + osf + rnf > 0));

    UPDATE w SET type_key = t.product_type_key
    FROM #w AS w
    JOIN dwh.dim_product_type AS t ON t.type_code = w.type_code AND t.product_type_key <> -1
    WHERE w.state = 'L';

    INSERT dwh.fact_machine_reading
        (source_udi, product_id, product_type_key, air_temperature_k, process_temperature_k, rotational_speed_rpm,
         torque_nm, tool_wear_min, machine_failure, twf, hdf, pwf, osf, rnf, etl_batch_id)
    SELECT udi, product_id, type_key, air_t, proc_t, speed, torque, wear, failure, twf, hdf, pwf, osf, rnf, @etl_batch_id
    FROM #w
    WHERE state = 'L';
    SET @loaded = @@ROWCOUNT;

    INSERT etl.dq_rejected_rows (etl_batch_id, rule_code, source_table, source_key, row_payload)
    SELECT @etl_batch_id, reject_rule, 'raw_ai4i', ISNULL(LEFT(record_raw, 50), ''), payload
    FROM #w WHERE state = 'R';

    EXEC etl.usp_log_dq @etl_batch_id, 'A02', @a02;
    EXEC etl.usp_log_dq @etl_batch_id, 'A01', @a01;
    EXEC etl.usp_log_dq @etl_batch_id, 'A03', @a03;

    INSERT etl.reconciliation (etl_batch_id, source_table, source_rows, duplicates_dropped, rejected_rows, loaded_rows)
    VALUES (@etl_batch_id, 'raw_ai4i', @source_rows, @a01, @a02, @loaded);

    IF EXISTS (SELECT 1 FROM etl.reconciliation
               WHERE etl_batch_id = @etl_batch_id AND source_table = 'raw_ai4i' AND difference <> 0)
        THROW 50002, 'Reconciliation failed for raw_ai4i: source rows <> duplicates + rejected + loaded.', 1;

    COMMIT TRANSACTION;
END;
GO
