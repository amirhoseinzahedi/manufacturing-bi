/*
  06_profile_raw_production.sql
  Data profiling of stg.raw_production: find the data-quality problems with queries.
  Expected results are for the generator with seed 42. Each result is a rule the ETL must implement later.

  T-SQL traps shown here
  - The default collation is case-INSENSITIVE, so  'm07' LIKE 'M[0-9][0-9]'  is TRUE. A check that
    should find lower-case codes must force a case-sensitive collation (COLLATE Latin1_General_CS_AS).
  - '=' and IN ignore TRAILING spaces, so  's2 ' = 'S2'  is TRUE. LIKE does not ignore them.
*/
USE ManufacturingBI;
GO

/* 1. volume and duplicates -------------------------------------------------------------- */
SELECT COUNT(*)                                   AS total_rows,            -- 22070
       COUNT(DISTINCT record_id)                  AS distinct_ids,          -- 21960
       COUNT(*) - COUNT(DISTINCT record_id)       AS duplicate_rows         -- 110
FROM stg.raw_production;

/* 2. date range ------------------------------------------------------------------------- */
SELECT MIN(TRY_CAST(prod_date AS DATE))            AS first_day,            -- 2024-12-01
       MAX(TRY_CAST(prod_date AS DATE))            AS last_day,             -- 2026-11-30
       COUNT(DISTINCT prod_date)                   AS distinct_days,        -- 610
       SUM(CASE WHEN TRY_CAST(prod_date AS DATE) IS NULL THEN 1 ELSE 0 END) AS unparsable_dates  -- 0
FROM stg.raw_production;

/* 3. inconsistent machine codes (case-sensitive on purpose) ------------------------------- */
SELECT machine_code, COUNT(*) AS n
FROM stg.raw_production
WHERE machine_code COLLATE Latin1_General_CS_AS NOT LIKE 'M[0-9][0-9]'
GROUP BY machine_code
ORDER BY n DESC;                                                              -- total of n = 441

-- the same count with the default (case-insensitive) collation: lower-case codes are hidden
SELECT COUNT(*) AS found_with_default_collation                               -- 315 (126 lower-case codes missed)
FROM stg.raw_production
WHERE machine_code NOT LIKE 'M[0-9][0-9]';

/* 4. malformed shift codes ---------------------------------------------------------------- */
SELECT '[' + shift_code + ']' AS shift_code_in_brackets, COUNT(*) AS n        -- ' s1' 30, 'S 3' 20, 's2 ' 16
FROM stg.raw_production
WHERE shift_code COLLATE Latin1_General_CS_AS NOT LIKE 'S[1-3]'
GROUP BY shift_code
ORDER BY n DESC;

-- the trap: IN / = ignore trailing spaces, so 's2 ' is not found
SELECT COUNT(*) AS found_with_not_in                                          -- 50 (the 16 rows of 's2 ' are hidden)
FROM stg.raw_production
WHERE shift_code NOT IN ('S1', 'S2', 'S3');

/* 5. missing and impossible values --------------------------------------------------------- */
SELECT
    SUM(CASE WHEN NULLIF(LTRIM(RTRIM(product_code)), '') IS NULL THEN 1 ELSE 0 END)                  AS missing_product_code,  -- 66
    SUM(CASE WHEN TRY_CAST(total_count AS INT) < 0 THEN 1 ELSE 0 END)                                AS negative_total_count,  -- 22
    SUM(CASE WHEN TRY_CAST(run_minutes AS INT) > TRY_CAST(planned_minutes AS INT) THEN 1 ELSE 0 END) AS run_exceeds_planned,   -- 22
    SUM(CASE WHEN TRY_CAST(ideal_cycle_sec AS INT) = 0 THEN 1 ELSE 0 END)                            AS zero_cycle_time        -- 11
FROM stg.raw_production;

/* 6. late-arriving rows (loaded more than one day after the production day) ---------------- */
SELECT COUNT(*) AS late_arriving_rows                                         -- 220
FROM stg.raw_production
WHERE DATEDIFF(DAY, TRY_CAST(prod_date AS DATE), TRY_CAST(source_load_date AS DATE)) > 1;

/* 7. rows that would violate the CHECK constraints of dwh.fact_production ------------------- */
SELECT COUNT(*) AS rows_breaking_good_plus_scrap_equals_total                 -- 22 (the negative-quantity rows)
FROM stg.raw_production
WHERE TRY_CAST(good_count AS INT) + TRY_CAST(scrap_count AS INT) <> TRY_CAST(total_count AS INT);
GO
