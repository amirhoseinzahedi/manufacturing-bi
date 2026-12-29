/*
  12_create_master_proc.sql
  The entry point of the warehouse load: etl.usp_run_etl, plus a monitoring view.
  Run after 08 to 11 (dimension and fact procedures).

  What one run does
    1. creates a row in etl.etl_batch (status Running)
    2. works out the starting point: Full = everything, Incremental = after the watermark of the
       last successful batch, minus 1 day of safety overlap
    3. in ONE transaction: dimensions -> fact_production -> fact_downtime -> fact_defect -> fact_sales
                           -> fact_machine_reading (public dataset AI4I)
    4. success: status Succeeded, finished_at, watermark_date
       failure: everything of the batch is rolled back, status Failed, the error text goes to notes,
                and the error is raised again

  Prerequisite: the staging tables are loaded (SSIS staging packages). This procedure only
  transforms and loads from staging.

  The public dataset (AI4I) is a static file: it has no load date, takes no part in the watermark,
  and is read completely on every run (rows already loaded are dropped as duplicates).
  Run 13_create_ai4i_objects.sql and 14_create_ai4i_proc.sql before running this procedure.

  Watermark = the LOWEST of the highest load dates of the four sources, so a source that is behind
  is never skipped. Sources that are ahead are read again; the duplicate rules and the MERGE make
  that harmless (it only shows as duplicates in the reconciliation). The 1-day overlap covers rows
  that arrive on the same day after a run.

  Safe to run more than once.
*/
USE ManufacturingBI;
GO

CREATE OR ALTER PROCEDURE etl.usp_run_etl
    @mode           VARCHAR(12) = 'Incremental',    -- 'Full' or 'Incremental'
    @effective_date DATE        = NULL,             -- effective date of dimension changes (default: today)
    @show_summary   BIT         = 1,                -- 1 = return the reconciliation of the batch at the end
    @etl_batch_id   INT         = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @mode NOT IN ('Full', 'Incremental')
        THROW 50020, 'Mode must be Full or Incremental.', 1;

    DECLARE @load_after DATE = NULL,
            @max_p DATE, @max_d DATE, @max_q DATE, @max_s DATE,
            @watermark DATE;

    -- 1) the batch row (committed at once, so that a failed run still leaves a trace)
    INSERT etl.etl_batch (notes) VALUES (CONCAT(N'Mode: ', @mode));
    SET @etl_batch_id = SCOPE_IDENTITY();

    BEGIN TRY
        -- 2) starting point
        IF @mode = 'Incremental'
        BEGIN
            SELECT TOP (1) @load_after = DATEADD(DAY, -1, watermark_date)
            FROM etl.etl_batch
            WHERE status = 'Succeeded' AND watermark_date IS NOT NULL
            ORDER BY etl_batch_id DESC;
            -- no successful batch yet: @load_after stays NULL, the run is a full load
        END;

        -- 3) everything or nothing
        BEGIN TRANSACTION;

            EXEC etl.usp_load_dimensions @effective_date = @effective_date;

            EXEC etl.usp_load_fact_production @etl_batch_id = @etl_batch_id, @load_after = @load_after, @max_load_date = @max_p OUTPUT;
            EXEC etl.usp_load_fact_downtime   @etl_batch_id = @etl_batch_id, @load_after = @load_after, @max_load_date = @max_d OUTPUT;
            EXEC etl.usp_load_fact_defect     @etl_batch_id = @etl_batch_id, @load_after = @load_after, @max_load_date = @max_q OUTPUT;
            EXEC etl.usp_load_fact_sales      @etl_batch_id = @etl_batch_id, @load_after = @load_after, @max_load_date = @max_s OUTPUT;
            EXEC etl.usp_load_fact_machine_reading @etl_batch_id = @etl_batch_id;

        COMMIT TRANSACTION;

        -- 4) success. MIN ignores NULLs; if no source had new rows, keep the previous watermark.
        SELECT @watermark = MIN(d)
        FROM (VALUES (@max_p), (@max_d), (@max_q), (@max_s)) AS v (d);

        IF @watermark IS NULL
            SELECT TOP (1) @watermark = watermark_date
            FROM etl.etl_batch
            WHERE status = 'Succeeded' AND watermark_date IS NOT NULL
            ORDER BY etl_batch_id DESC;

        UPDATE etl.etl_batch
        SET status = 'Succeeded', finished_at = SYSDATETIME(), watermark_date = @watermark
        WHERE etl_batch_id = @etl_batch_id;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;

        UPDATE etl.etl_batch
        SET status = 'Failed', finished_at = SYSDATETIME(),
            notes = LEFT(CONCAT(notes, N' | ERROR ', ERROR_NUMBER(), N' in ', ISNULL(ERROR_PROCEDURE(), N'?'),
                                N': ', ERROR_MESSAGE()), 500)
        WHERE etl_batch_id = @etl_batch_id;

        THROW;      -- the caller (SSIS, SQL Agent, SSMS) must see the failure
    END CATCH;

    IF @show_summary = 1
        SELECT b.etl_batch_id, b.status, b.watermark_date,
               r.source_table, r.source_rows, r.duplicates_dropped, r.rejected_rows, r.loaded_rows, r.difference
        FROM etl.etl_batch AS b
        JOIN etl.reconciliation AS r ON r.etl_batch_id = b.etl_batch_id
        WHERE b.etl_batch_id = @etl_batch_id
        ORDER BY r.source_table;
END;
GO

/* --------------------------------------------------------------- monitoring view */
CREATE OR ALTER VIEW etl.vw_batch_summary
AS
SELECT b.etl_batch_id, b.started_at, b.finished_at, b.status, b.watermark_date,
       DATEDIFF(SECOND, b.started_at, b.finished_at) AS duration_sec,
       r.source_table, r.source_rows, r.duplicates_dropped, r.rejected_rows, r.loaded_rows, r.difference,
       b.notes
FROM etl.etl_batch AS b
LEFT JOIN etl.reconciliation AS r ON r.etl_batch_id = b.etl_batch_id;
GO
