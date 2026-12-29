# ETL Rules: Cleaning, Loading and Reconciliation

The contract of the ETL. For every data-quality problem in `requirements.md` section 7 it states **what the pipeline does**, so that the SSIS packages, the control tables and the reconciliation page all follow one set of rules.

## 1. Principles

| Principle | Meaning |
|---|---|
| Staging is raw | `stg` tables are exact copies of the files. Nothing is fixed or typed there. |
| Never lose a row silently | Every source row ends in exactly one place: loaded, dropped as duplicate, or rejected. Anything else is a bug. |
| Fix only what is certain | A value is corrected only when the correct value is known (for example `M-07` is `M07`). Guessing is not allowed, so a negative quantity is rejected, never "made positive". |
| Real events are kept | A production row or defect with an unknown attribute is still a real event. It is loaded with the Unknown member (key `-1`) so totals stay correct. |
| Rejected rows are quarantined | They go to `etl.dq_rejected_rows` with the rule code and the full row, so they can be fixed at the source and reloaded. |
| Everything is counted | Each rule writes one row per batch to `etl.dq_log` (rule code, number of rows). |
| Repeatable | A second run must not change the warehouse (`UNIQUE` on every `source_*_id`, MERGE for dimensions and sales). |

## 2. Processing order inside a batch

Dimensions first, then facts in this order (a defect needs its production row to find the product):

1. Dimensions: lines, shifts, products, customers, stop reasons, defect types, machines (SCD Type 2)
2. `fact_production`
3. `fact_downtime`
4. `fact_defect`
5. `fact_sales`
6. Reconciliation row per source file, batch closed as Succeeded (or Failed)

Inside every file the rules run in the order of their codes (duplicates first, rejects before "map to Unknown"), and every rule counts only the rows still in the flow when it runs.

Each execution of a fact load procedure needs its own `etl_batch_id`. Running the same procedure twice with the same batch is refused (error 50003); a rerun with a new batch loads nothing new, because rows already in the fact table are dropped as duplicates (P01).

## 3. Rule catalog

Actions: **DROPPED** (duplicate removed), **CORRECTED** (value fixed, row loaded), **REJECTED** (row quarantined, not loaded), **MAPPED_TO_UNKNOWN** (row loaded with key `-1`), **INFO** (counted only).
*Expected* counts are for the generator with seed 42 and are the numbers the finished ETL must produce.
Load order: dimensions, `fact_production`, `fact_downtime`, `fact_defect`. The product of a defect comes from `fact_production`, so it must be loaded first.

### 3.1 `raw_production` (22,070 source rows)

| Code | Rule | Condition | Treatment | Action | Expected |
|---|---|---|---|---|---|
| P01 | DUPLICATE_ROW | Same `record_id` appears more than once | Keep the first copy | DROPPED | 110 |
| P02 | STD_MACHINE_CODE | `machine_code` is not `Mnn` | Trim, upper-case, remove `-`, zero-pad (`M-07`, `m07`, `M7`, ` M07 ` become `M07`) | CORRECTED | 439 |
| P03 | STD_SHIFT_CODE | `shift_code` is not `S1`, `S2`, `S3` | Trim, upper-case, remove spaces (` s1`, `s2 `, `S 3`) | CORRECTED | 66 |
| P04 | INVALID_COUNTS | Any count is missing, not a number or negative, or `good + scrap <> total` | Quarantine the row (the true count is unknown) | REJECTED | 22 |
| P05 | RUN_EXCEEDS_PLANNED | A minutes value is missing or not a number, `planned <= 0`, `run < 0` or `run > planned` | Quarantine the row | REJECTED | 22 |
| P06 | MISSING_PRODUCT | `product_code` empty | Load with `product_key = -1` (two products per line, so it cannot be inferred) | MAPPED_TO_UNKNOWN | 66 |
| P07 | ZERO_CYCLE_TIME | `ideal_cycle_sec <= 0` | Replace with the product's master cycle time. If the product is unknown, set NULL. | CORRECTED | 11 (11 replaced, 0 NULL) |
| P08 | LATE_ARRIVING | Load date is more than 1 day after the production day | Load normally under the production date, never under the load date | INFO | 220 |
| P09 | UNPARSABLE_KEY_OR_DATE | `record_id`, `prod_date` or `source_load_date` is not valid, or `prod_date` is not in `dim_date` | Quarantine the row. Checked first, before any other rule. | REJECTED | 0 |

Loaded: **21,916** rows (22,070 - 110 duplicates - 44 rejected).

### 3.2 `raw_downtime_events` (58,320 source rows)

| Code | Rule | Condition | Treatment | Action | Expected |
|---|---|---|---|---|---|
| D01 | DUPLICATE_ROW | Same `event_id` more than once | Keep the first copy | DROPPED | 290 |
| D02 | STD_MACHINE_CODE | `machine_code` is not `Mnn` | Same as P02 | CORRECTED | 1,161 |
| D03 | INVALID_DURATION | Duration is missing or `<= 0`, a stop time is missing, or `stop_end < stop_start` | Quarantine the row (defensive rule, none in this data) | REJECTED | 0 |
| D04 | MISSING_REASON | `reason_code` empty | Load with `stop_reason_key = -1` | MAPPED_TO_UNKNOWN | 464 |
| D05 | LATE_ARRIVING | Load date more than 1 day after the day | Same as P08 | INFO | 580 |
| D06 | UNPARSABLE_KEY_OR_DATE | `event_id`, `prod_date` or `source_load_date` is not valid, or `prod_date` is not in `dim_date` | Quarantine the row. Checked first. | REJECTED | 0 |

Loaded: **58,030** rows.

### 3.3 `raw_quality_defects` (122,918 source rows)

| Code | Rule | Condition | Treatment | Action | Expected |
|---|---|---|---|---|---|
| Q01 | DUPLICATE_ROW | Same `defect_id` more than once | Keep the first copy | DROPPED | 368 |
| Q02 | STD_MACHINE_CODE | `machine_code` is not `Mnn` | Same as P02 | CORRECTED | 2,451 |
| Q03 | PRODUCT_NOT_FOUND | No loaded production row for the same day, machine and shift | Load with `product_key = -1`. These are defects of the 44 rejected production rows. | MAPPED_TO_UNKNOWN | 238 |
| Q04 | LATE_ARRIVING | Load date more than 1 day after the day | Same as P08 | INFO | 1,225 |
| Q05 | INVALID_QTY | `defect_qty` is missing or `< 0` | Quarantine the row (defensive rule, none in this data) | REJECTED | 0 |
| Q06 | UNPARSABLE_KEY_OR_DATE | `defect_id`, `prod_date` or `source_load_date` is not valid, or `prod_date` is not in `dim_date` | Quarantine the row. Checked first. | REJECTED | 0 |

Loaded: **122,550** rows. The product of a defect is looked up from `fact_production` because the defect file has no product column.

### 3.4 `raw_sales_orders` (7,125 source rows)

| Code | Rule | Condition | Treatment | Action | Expected |
|---|---|---|---|---|---|
| S01 | DUPLICATE_ROW | Same `order_id` more than once in the data being loaded | Keep the latest version (highest `last_updated_date`) | DROPPED | 21 |
| S02 | MISSING_CUSTOMER | `customer_code` empty | Load with `customer_key = -1` | MAPPED_TO_UNKNOWN | 14 |
| S03 | NEGATIVE_QTY_DELIVERED | `qty_delivered < 0` | Quarantine the row | REJECTED | 7 |
| S04 | INVALID_ORDER_ROW | `order_id` missing, a date invalid or not in `dim_date`, unknown status, or quantity or price missing or invalid | Quarantine the row. Checked first. | REJECTED | 0 |
| S05 | ORDER_UPDATED | Order already in `fact_sales` and a business value changed | Update the existing row (MERGE) | INFO | 0 |

`fact_sales` is loaded with MERGE because it is an accumulating snapshot. The incremental column is `last_updated_date`, stored in `source_load_date`. An order already in the fact table is not a duplicate: it is updated only if a business value changed. For this file, `loaded_rows` in `etl.reconciliation` counts the rows that went into the MERGE (inserted, updated and unchanged).

Loaded: **7,097** rows.

### 3.5 `raw_ai4i` (10,000 source rows, public dataset)

| Code | Rule | Condition | Treatment | Action | Expected |
|---|---|---|---|---|---|
| A01 | DUPLICATE_ROW | Same `UDI` more than once | Keep the first copy | DROPPED | 0 |
| A02 | INVALID_VALUE | `UDI` or a measurement is missing or not a number, type is not L, M or H, or a failure flag is not 0 or 1 | Quarantine the row. Checked first. | REJECTED | 0 |
| A03 | LABEL_MODE_MISMATCH | `Machine failure` disagrees with the five failure-mode flags | Load the row unchanged and count it. It is a real row of the source. | INFO | 27 |

Loaded: **10,000** rows. The file is static, so there is no watermark: each run reads all of staging and rows already loaded are dropped as duplicates (A01).

### 3.6 All files

| Code | Rule | Condition | Treatment | Action | Expected |
|---|---|---|---|---|---|
| G01 | UNMATCHED_DIMENSION_KEY | A cleaned business code is not found in its dimension | Load with key `-1` | MAPPED_TO_UNKNOWN | 0 |

If G01 is greater than zero, a master-data file is incomplete or a code format is new. It is a signal to investigate, not noise.

## 4. Derived values calculated in the ETL

| Column | Rule |
|---|---|
| `line_key` (production, downtime, defect) | Line of the machine on the production date |
| `line_key` (sales) | Line of the ordered product |
| `date_key` | `yyyymmdd` of the **production date**, not of the load date |
| `fact_sales.delivery_date_key` | `-1` while the order is not delivered |
| `fact_sales.days_late` | Delivery date minus promised date; NULL until delivered |
| `fact_sales.is_on_time` | 1 if delivered on or before the promised date, 0 if later, NULL until delivered |
| `fact_production.ideal_cycle_sec` | After rule P07, always > 0 or NULL |

## 5. Dimension loading

| Dimension | Source | Method |
|---|---|---|
| `dim_date` | Generated script (`03_load_dim_date.sql`) | Not part of the batch |
| `dim_line`, `dim_shift`, `dim_product`, `dim_customer`, `dim_stop_reason`, `dim_defect_type` | `ref_*.csv` | SCD Type 1: MERGE on the business code, new codes inserted, changed attributes overwritten |
| `dim_machine` | `ref_machines.csv` | SCD Type 2: a changed name or line closes the current row (`valid_to`, `is_current = 0`) and inserts a new row. Facts use the row valid on the production date. |

## 6. Incremental load and late-arriving data

- Each batch remembers a **watermark**: the highest `source_load_date` it processed (`etl.etl_batch.watermark_date`).
- The next batch reads only rows with `source_load_date` greater than the last successful watermark. A late row has a late load date, so it is picked up in the batch in which it arrives and stored under its real production date.
- Inserts are protected by the `UNIQUE` constraint on `source_*_id`, so reading a row twice cannot duplicate it.
- `fact_sales` is different: an order changes (Open becomes Delivered). Rows with `last_updated_date` greater than the watermark are MERGEd: new orders inserted, existing orders updated.

## 7. Reconciliation (acceptance criterion AC-02)

For every source file and every batch the ETL writes one row to `etl.reconciliation`:

`source_rows = duplicates_dropped + rejected_rows + loaded_rows`, and the column `difference` must be 0.

Expected result of the first full load (seed 42):

| Source file | Source rows | Duplicates dropped | Rejected | Loaded | Difference |
|---|---|---|---|---|---|
| raw_production | 22,070 | 110 | 44 | 21,916 | 0 |
| raw_downtime_events | 58,320 | 290 | 0 | 58,030 | 0 |
| raw_quality_defects | 122,918 | 368 | 0 | 122,550 | 0 |
| raw_sales_orders | 7,125 | 21 | 7 | 7,097 | 0 |

The Power BI reconciliation page shows this table and compares the loaded counts with the warehouse and with the dashboard totals.

## 8. Decisions I want to be able to defend

- **Reject, not repair, negative quantities.** The sign error could be a typing mistake, but the true value could also be different. Only the source owner knows, so the row is quarantined and reported.
- **Keep production rows with an unknown product.** The machine really ran. Dropping the row would understate output and OEE for that line.
- **Correct the zero cycle time from master data.** The cycle time is a property of the product, and the master value is reliable, so this is a certain fix, not a guess.
- **Standardize codes instead of rejecting.** `M-07` is unambiguously `M07`. Rejecting it would delete valid production for no reason.

## 9. Running the ETL

`etl.usp_run_etl @mode = 'Full' | 'Incremental'` is the single entry point. It creates a batch, runs the dimension load, the four plant fact loads and the public dataset load in one transaction, and records the result.

- **Full**: reads all staging rows.
- **Incremental**: reads rows after the watermark of the last successful batch, minus one day of safety overlap. Rows read again are harmless: the duplicate rules (P01, D01, Q01) drop them and the `fact_sales` MERGE finds no change.
- **Watermark**: the lowest of the highest load dates of the four sources, so a source that is behind is never skipped.
- **Public dataset**: `ai4i2020.csv` is a static file. It has no load date and takes no part in the watermark. It is read completely on every run, and rows already loaded are dropped as duplicates (A01).
- **Failure**: the whole batch is rolled back, the batch is marked `Failed` with the error text in `notes`, and the error is raised again. The next run starts from the last successful batch.
- **Monitoring**: `etl.vw_batch_summary` shows every batch with the reconciliation of each source file.