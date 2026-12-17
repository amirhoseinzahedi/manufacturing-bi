/*
  05_load_staging_manual.sql
  MANUAL load of all source files into the staging tables, for exploration and profiling.
  The real, repeatable load is done by SSIS later; this script is how you look at the data first.

  BEFORE YOU RUN
  1. Set @raw_dir and @ref_dir below to the folders on YOUR computer (keep the trailing backslash).
     Do not commit your personal paths: run  git restore sql/05_load_staging_manual.sql  afterwards.
  2. BULK INSERT is executed by the SQL Server SERVICE, not by you. That account needs read permission
     on the folders (typical error: "Operating system error code 5 (Access is denied)").
     Fix: grant read access on the data folder to  NT SERVICE\MSSQLSERVER,  or copy the CSV files
     to a folder the service can read.

  Every run empties each staging table first, so it is safe to run again.
*/
USE ManufacturingBI;
GO
SET NOCOUNT ON;

DECLARE @raw_dir NVARCHAR(400) = N'C:\path\to\manufacturing-bi\data\raw\';
DECLARE @ref_dir NVARCHAR(400) = N'C:\path\to\manufacturing-bi\data\reference\';

DECLARE @jobs TABLE (tbl SYSNAME NOT NULL, full_path NVARCHAR(600) NOT NULL);
INSERT @jobs (tbl, full_path) VALUES
    (N'stg.raw_production',      @raw_dir + N'raw_production.csv'),
    (N'stg.raw_downtime_events', @raw_dir + N'raw_downtime_events.csv'),
    (N'stg.raw_quality_defects', @raw_dir + N'raw_quality_defects.csv'),
    (N'stg.raw_sales_orders',    @raw_dir + N'raw_sales_orders.csv'),
    (N'stg.ref_lines',           @ref_dir + N'ref_lines.csv'),
    (N'stg.ref_machines',        @ref_dir + N'ref_machines.csv'),
    (N'stg.ref_products',        @ref_dir + N'ref_products.csv'),
    (N'stg.ref_customers',       @ref_dir + N'ref_customers.csv'),
    (N'stg.ref_stop_reasons',    @ref_dir + N'ref_stop_reasons.csv'),
    (N'stg.ref_defect_types',    @ref_dir + N'ref_defect_types.csv'),
    (N'stg.ref_shifts',          @ref_dir + N'ref_shifts.csv');

DECLARE @tbl SYSNAME, @path NVARCHAR(600), @sql NVARCHAR(MAX);
DECLARE job_cursor CURSOR LOCAL FAST_FORWARD FOR SELECT tbl, full_path FROM @jobs;
OPEN job_cursor;
FETCH NEXT FROM job_cursor INTO @tbl, @path;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'TRUNCATE TABLE ' + @tbl + N';
BULK INSERT ' + @tbl + N' FROM ''' + REPLACE(@path, N'''', N'''''') + N'''
WITH (FORMAT = ''CSV'', FIRSTROW = 2, FIELDTERMINATOR = '','', ROWTERMINATOR = ''0x0a'',
      CODEPAGE = ''65001'', KEEPNULLS, TABLOCK);';
    PRINT N'Loading ' + @tbl + N' from ' + @path;
    EXEC sys.sp_executesql @sql;
    FETCH NEXT FROM job_cursor INTO @tbl, @path;
END
CLOSE job_cursor;
DEALLOCATE job_cursor;

/* row counts (expected values are for the generator with seed 42) */
SELECT N'stg.raw_production'      AS staging_table, COUNT(*) AS row_count, 22070  AS expected FROM stg.raw_production      UNION ALL
SELECT N'stg.raw_downtime_events',                  COUNT(*),              58320            FROM stg.raw_downtime_events UNION ALL
SELECT N'stg.raw_quality_defects',                  COUNT(*),              122918           FROM stg.raw_quality_defects UNION ALL
SELECT N'stg.raw_sales_orders',                     COUNT(*),              7125             FROM stg.raw_sales_orders    UNION ALL
SELECT N'stg.ref_lines',                            COUNT(*),              4                FROM stg.ref_lines           UNION ALL
SELECT N'stg.ref_machines',                         COUNT(*),              12               FROM stg.ref_machines        UNION ALL
SELECT N'stg.ref_products',                         COUNT(*),              8                FROM stg.ref_products        UNION ALL
SELECT N'stg.ref_customers',                        COUNT(*),              15               FROM stg.ref_customers       UNION ALL
SELECT N'stg.ref_stop_reasons',                     COUNT(*),              11               FROM stg.ref_stop_reasons    UNION ALL
SELECT N'stg.ref_defect_types',                     COUNT(*),              8                FROM stg.ref_defect_types    UNION ALL
SELECT N'stg.ref_shifts',                           COUNT(*),              3                FROM stg.ref_shifts;
GO
