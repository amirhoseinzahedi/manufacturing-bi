/*
  08_create_dimension_procs.sql
  Stored procedures (schema etl) that load the dimensions from the staging tables.

  Type 1 (overwrite)  : dim_line, dim_shift, dim_product, dim_customer, dim_stop_reason, dim_defect_type  -> MERGE
  Type 2 (history)    : dim_machine -> close the old row, insert a new row (see below)
  Entry point         : etl.usp_load_dimensions   (runs everything in ONE transaction)

  Rules (docs/etl_rules.md section 5)
  - Business codes are trimmed and upper-cased; rows with an empty code are ignored.
  - The Unknown member (key -1) is never changed or deleted: there is no "WHEN NOT MATCHED BY SOURCE".
  - Changes are detected NULL-safely with  EXISTS (SELECT s.x EXCEPT SELECT t.x)  because  <>  is never true when
    one side is NULL.
  - Safe to run more than once: a second run changes nothing.

  SCD Type 2 for dim_machine
    valid_from <= date < valid_to identifies the version valid on a date; the current row has valid_to = 9999-12-31.
    First load: valid_from = 1900-01-01, so facts of any date find a machine version.
    Change    : the current row is closed with valid_to = @effective_date and a new row starts on @effective_date.
    @effective_date defaults to today (the day the change is noticed).
    A second change on the day the current version started overwrites that version, otherwise the UNIQUE
    (machine_code, valid_from) constraint would be violated.
*/
USE ManufacturingBI;
GO

/* ------------------------------------------------------------- Type 1: dim_line */
CREATE OR ALTER PROCEDURE etl.usp_load_dim_line
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    MERGE dwh.dim_line AS t
    USING (
        SELECT UPPER(LTRIM(RTRIM(line_code))) AS line_code,
               LTRIM(RTRIM(line_name))        AS line_name
        FROM stg.ref_lines
        WHERE NULLIF(LTRIM(RTRIM(line_code)), '') IS NOT NULL
    ) AS s
        ON t.line_code = s.line_code
    WHEN MATCHED AND EXISTS (SELECT s.line_name EXCEPT SELECT t.line_name) THEN
        UPDATE SET t.line_name = s.line_name
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (line_code, line_name) VALUES (s.line_code, s.line_name);
END;
GO

/* ------------------------------------------------------------ Type 1: dim_shift */
CREATE OR ALTER PROCEDURE etl.usp_load_dim_shift
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    MERGE dwh.dim_shift AS t
    USING (
        SELECT UPPER(LTRIM(RTRIM(shift_code)))  AS shift_code,
               LTRIM(RTRIM(shift_name))         AS shift_name,
               TRY_CAST(start_hour AS TINYINT)  AS start_hour,
               TRY_CAST(end_hour   AS TINYINT)  AS end_hour
        FROM stg.ref_shifts
        WHERE NULLIF(LTRIM(RTRIM(shift_code)), '') IS NOT NULL
    ) AS s
        ON t.shift_code = s.shift_code
    WHEN MATCHED AND EXISTS (SELECT s.shift_name, s.start_hour, s.end_hour
                             EXCEPT
                             SELECT t.shift_name, t.start_hour, t.end_hour) THEN
        UPDATE SET t.shift_name = s.shift_name, t.start_hour = s.start_hour, t.end_hour = s.end_hour
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (shift_code, shift_name, start_hour, end_hour)
        VALUES (s.shift_code, s.shift_name, s.start_hour, s.end_hour);
END;
GO

/* ---------------------------------------------------------- Type 1: dim_product */
CREATE OR ALTER PROCEDURE etl.usp_load_dim_product
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    MERGE dwh.dim_product AS t
    USING (
        SELECT UPPER(LTRIM(RTRIM(product_code)))        AS product_code,
               LTRIM(RTRIM(product_name))               AS product_name,
               UPPER(LTRIM(RTRIM(line_code)))           AS line_code,
               TRY_CAST(ideal_cycle_sec AS INT)         AS ideal_cycle_sec,
               TRY_CAST(unit_cost AS DECIMAL(10,2))     AS unit_cost
        FROM stg.ref_products
        WHERE NULLIF(LTRIM(RTRIM(product_code)), '') IS NOT NULL
    ) AS s
        ON t.product_code = s.product_code
    WHEN MATCHED AND EXISTS (SELECT s.product_name, s.line_code, s.ideal_cycle_sec, s.unit_cost
                             EXCEPT
                             SELECT t.product_name, t.line_code, t.ideal_cycle_sec, t.unit_cost) THEN
        UPDATE SET t.product_name = s.product_name, t.line_code = s.line_code,
                   t.ideal_cycle_sec = s.ideal_cycle_sec, t.unit_cost = s.unit_cost
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (product_code, product_name, line_code, ideal_cycle_sec, unit_cost)
        VALUES (s.product_code, s.product_name, s.line_code, s.ideal_cycle_sec, s.unit_cost);
END;
GO

/* --------------------------------------------------------- Type 1: dim_customer */
CREATE OR ALTER PROCEDURE etl.usp_load_dim_customer
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    MERGE dwh.dim_customer AS t
    USING (
        SELECT UPPER(LTRIM(RTRIM(customer_code))) AS customer_code,
               LTRIM(RTRIM(customer_name))        AS customer_name,
               NULLIF(LTRIM(RTRIM(region)), '')   AS region
        FROM stg.ref_customers
        WHERE NULLIF(LTRIM(RTRIM(customer_code)), '') IS NOT NULL
    ) AS s
        ON t.customer_code = s.customer_code
    WHEN MATCHED AND EXISTS (SELECT s.customer_name, s.region EXCEPT SELECT t.customer_name, t.region) THEN
        UPDATE SET t.customer_name = s.customer_name, t.region = s.region
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (customer_code, customer_name, region)
        VALUES (s.customer_code, s.customer_name, s.region);
END;
GO

/* ------------------------------------------------------- Type 1: dim_stop_reason */
CREATE OR ALTER PROCEDURE etl.usp_load_dim_stop_reason
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    MERGE dwh.dim_stop_reason AS t
    USING (
        SELECT UPPER(LTRIM(RTRIM(reason_code)))                  AS reason_code,
               LTRIM(RTRIM(reason_name))                         AS reason_name,
               LTRIM(RTRIM(category))                            AS category,
               COALESCE(TRY_CAST(LTRIM(RTRIM(is_failure)) AS BIT), 0) AS is_failure
        FROM stg.ref_stop_reasons
        WHERE NULLIF(LTRIM(RTRIM(reason_code)), '') IS NOT NULL
    ) AS s
        ON t.reason_code = s.reason_code
    WHEN MATCHED AND EXISTS (SELECT s.reason_name, s.category, s.is_failure
                             EXCEPT
                             SELECT t.reason_name, t.category, t.is_failure) THEN
        UPDATE SET t.reason_name = s.reason_name, t.category = s.category, t.is_failure = s.is_failure
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (reason_code, reason_name, category, is_failure)
        VALUES (s.reason_code, s.reason_name, s.category, s.is_failure);
END;
GO

/* ------------------------------------------------------- Type 1: dim_defect_type */
CREATE OR ALTER PROCEDURE etl.usp_load_dim_defect_type
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    MERGE dwh.dim_defect_type AS t
    USING (
        SELECT UPPER(LTRIM(RTRIM(defect_code))) AS defect_code,
               LTRIM(RTRIM(defect_name))        AS defect_name
        FROM stg.ref_defect_types
        WHERE NULLIF(LTRIM(RTRIM(defect_code)), '') IS NOT NULL
    ) AS s
        ON t.defect_code = s.defect_code
    WHEN MATCHED AND EXISTS (SELECT s.defect_name EXCEPT SELECT t.defect_name) THEN
        UPDATE SET t.defect_name = s.defect_name
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (defect_code, defect_name) VALUES (s.defect_code, s.defect_name);
END;
GO

/* ------------------------------------------------------------- Type 2: dim_machine */
CREATE OR ALTER PROCEDURE etl.usp_load_dim_machine
    @effective_date DATE = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @effective_date = COALESCE(@effective_date, CAST(SYSDATETIME() AS DATE));

    SELECT UPPER(LTRIM(RTRIM(machine_code))) AS machine_code,
           LTRIM(RTRIM(machine_name))        AS machine_name,
           UPPER(LTRIM(RTRIM(line_code)))    AS line_code,
           TRY_CAST(install_year AS SMALLINT) AS install_year
    INTO #src
    FROM stg.ref_machines
    WHERE NULLIF(LTRIM(RTRIM(machine_code)), '') IS NOT NULL;

    -- 1) a change on the day the current version started: overwrite that version
    UPDATE t
    SET machine_name = s.machine_name, line_code = s.line_code, install_year = s.install_year
    FROM dwh.dim_machine AS t
    JOIN #src AS s ON s.machine_code = t.machine_code
    WHERE t.is_current = 1 AND t.machine_key <> -1 AND t.valid_from = @effective_date
      AND EXISTS (SELECT s.machine_name, s.line_code, s.install_year
                  EXCEPT
                  SELECT t.machine_name, t.line_code, t.install_year);

    -- 2) a change on any later day: close the current version
    UPDATE t
    SET valid_to = @effective_date, is_current = 0
    FROM dwh.dim_machine AS t
    JOIN #src AS s ON s.machine_code = t.machine_code
    WHERE t.is_current = 1 AND t.machine_key <> -1
      AND EXISTS (SELECT s.machine_name, s.line_code, s.install_year
                  EXCEPT
                  SELECT t.machine_name, t.line_code, t.install_year);

    -- 3) machines without a current row (new machines, or versions just closed): insert the current version
    INSERT dwh.dim_machine (machine_code, machine_name, line_code, install_year, valid_from, valid_to, is_current)
    SELECT s.machine_code, s.machine_name, s.line_code, s.install_year,
           CASE WHEN EXISTS (SELECT 1 FROM dwh.dim_machine AS h WHERE h.machine_code = s.machine_code)
                THEN @effective_date                 -- known machine, new version
                ELSE CAST('1900-01-01' AS DATE)      -- machine seen for the first time
           END,
           CAST('9999-12-31' AS DATE),
           1
    FROM #src AS s
    WHERE NOT EXISTS (SELECT 1 FROM dwh.dim_machine AS c
                      WHERE c.machine_code = s.machine_code AND c.is_current = 1);
END;
GO

/* ------------------------------------------------------------------- entry point */
CREATE OR ALTER PROCEDURE etl.usp_load_dimensions
    @effective_date DATE = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;     -- any error rolls the whole dimension load back

    BEGIN TRANSACTION;
        EXEC etl.usp_load_dim_line;
        EXEC etl.usp_load_dim_shift;
        EXEC etl.usp_load_dim_product;
        EXEC etl.usp_load_dim_customer;
        EXEC etl.usp_load_dim_stop_reason;
        EXEC etl.usp_load_dim_defect_type;
        EXEC etl.usp_load_dim_machine @effective_date = @effective_date;
    COMMIT TRANSACTION;
END;
GO
