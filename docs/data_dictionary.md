# Data Dictionary

Every table and column of the Manufacturing Performance BI warehouse, the values the small dimensions hold, the staging-to-warehouse mapping and the business definition of every KPI.

How this document relates to the others: [data_model.md](data_model.md) explains **why** the model is designed this way, [etl_rules.md](etl_rules.md) explains **how** dirty data is treated, and this document explains **what every column means**. The column lists below were generated from the `CREATE TABLE` scripts in `sql/`, so names and types match the database. The descriptions were written by hand.

## 1. Conventions

| Topic | Convention |
|---|---|
| Schemas | `stg` staging (raw text), `dwh` warehouse (star schema), `etl` control and data-quality tables |
| Names | `snake_case`. Dimensions `dim_*`, facts `fact_*`. |
| Keys | Every dimension has an integer surrogate key `*_key` (IDENTITY). `dim_date` uses the smart key `yyyymmdd`. Business codes (`line_code`, ...) are kept as attributes and are unique, except in `dim_machine`. |
| Unknown member | Every dimension has a row with key `-1`. A fact row whose attribute is missing or not found points to it instead of being dropped. |
| Dates in facts | Facts carry the **production** or **order** date, never the load date. The load date is only lineage (`source_load_date`). |
| Measures | Facts store additive measures only (minutes, counts, amounts). Ratios are never stored: they are calculated in the semantic model. |
| Lineage | Every fact row has `etl_batch_id` (the run that loaded it) and `source_load_date`, and a `source_*_id` that is unique, so a row can be traced to the source file and cannot be loaded twice. |
| Time | The data covers 2024-12-01 to 2026-11-30. The plant does not work on Fridays and on the fixed holidays marked in `dim_date`. |
| Language | Names and descriptions are in English. Jalali month names are transliterated. |

## 2. Overview

| Layer | Table | Purpose | Grain |
|---|---|---|---|
| dwh | `dim_date` | Calendar, Gregorian and Jalali | One day |
| dwh | `dim_line`, `dim_machine`, `dim_shift`, `dim_product`, `dim_customer`, `dim_stop_reason`, `dim_defect_type` | Descriptive attributes | One member (machines: one version) |
| dwh | `fact_production` | Planned and run minutes, units produced, good and scrap | Machine, shift, day |
| dwh | `fact_downtime` | Stop events with reason and duration | One stop |
| dwh | `fact_defect` | Defective units by type | Defect type, machine, shift, day |
| dwh | `fact_sales` | Orders, quantities, amounts, delivery timeliness | One order |
| dwh | `dim_product_type`, `fact_machine_reading` | Public dataset AI4I 2020: sensor readings and failure labels. Separate from the plant tables. | One reading |
| etl | `etl_batch`, `dq_rule`, `dq_log`, `dq_rejected_rows`, `reconciliation` | Control of the ETL and data-quality evidence | Run, rule, rejected row |
| stg | `raw_*`, `ref_*` | Exact text copy of the source files | One file row |

Relationships: every fact table points to the dimensions with the `*_key` columns (`fact_sales` uses `dim_date` three times: order, promised and delivery date). Each fact also points to `etl.etl_batch`. The diagram is in [data_model.md](data_model.md).


## 3. Dimensions

### `dwh.dim_date`

Calendar, Gregorian and Jalali. **Grain:** date, one row per day plus Unknown. **Rows after a full load of the sample data:** 1,462.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `date_key` | int | no | PK | Smart key `yyyymmdd`, for example `20260315`. `-1` = Unknown date. |
| `full_date` | date | no |  | Calendar date (Gregorian). |
| `year` | smallint | no |  | Gregorian year. |
| `quarter` | tinyint | no |  | Gregorian quarter, 1 to 4. |
| `month_number` | tinyint | no |  | Gregorian month, 1 to 12. |
| `month_name` | nvarchar(20) | no |  | English month name. |
| `day_of_month` | tinyint | no |  | Day of the Gregorian month. |
| `day_of_week_number` | tinyint | no |  | Plant calendar: 1 = Saturday ... 7 = Friday. |
| `day_name` | nvarchar(20) | no |  | English day name. |
| `iso_week` | tinyint | no |  | ISO week number. |
| `is_weekend` | bit | no |  | 1 on Friday (the plant's weekend). |
| `is_holiday` | bit | no |  | 1 on the fixed solar-calendar public holidays (1-4, 12 and 13 Farvardin, 14 and 15 Khordad, 22 Bahman). Religious holidays that depend on the lunar calendar are not included. |
| `jalali_year` | smallint | no |  | Jalali (Persian) year. |
| `jalali_month_number` | tinyint | no |  | Jalali month, 1 to 12. |
| `jalali_month_name` | nvarchar(20) | no |  | Jalali month name (transliterated). |
| `jalali_day` | tinyint | no |  | Day of the Jalali month. |
| `jalali_year_month` | varchar(10) | no |  | Jalali year and month as text, for example `1405-01`. Sorts correctly. |

### `dwh.dim_line`

Production lines. **Grain:** line. **Rows after a full load of the sample data:** 5.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `line_key` | int | no | PK | Surrogate key. `-1` = Unknown. |
| `line_code` | varchar(20) | no |  | Business code (`L1` to `L4`). Unique. |
| `line_name` | nvarchar(100) | no |  | Name of the production line. |

### `dwh.dim_machine`

Machines with history (SCD Type 2). **Grain:** machine version. **Rows after a full load of the sample data:** 13.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `machine_key` | int | no | PK | Surrogate key. One row per machine **version** (SCD Type 2). `-1` = Unknown. |
| `machine_code` | varchar(20) | no |  | Business code (`M01` to `M12`). Not unique alone: one machine can have several versions. |
| `machine_name` | nvarchar(100) | no |  | Name of the machine. |
| `line_code` | varchar(20) | no |  | Line the machine belongs to in this version. Descriptive attribute, not a relationship; facts carry their own `line_key`. |
| `install_year` | smallint | yes |  | Year the machine was installed. |
| `valid_from` | date | no |  | First day this version is valid. `1900-01-01` for the first version of a machine. |
| `valid_to` | date | no |  | Day this version stops being valid (exclusive). `9999-12-31` for the current version. A fact is matched with `valid_from <= date < valid_to`. |
| `is_current` | bit | no |  | 1 for the current version of the machine. |

### `dwh.dim_shift`

Shifts. **Grain:** shift. **Rows after a full load of the sample data:** 4.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `shift_key` | int | no | PK | Surrogate key. `-1` = Unknown. |
| `shift_code` | varchar(10) | no |  | Business code: `S1`, `S2`, `S3`. |
| `shift_name` | nvarchar(50) | no |  | Morning, Evening or Night. |
| `start_hour` | tinyint | yes |  | Hour the shift starts (0 to 23). |
| `end_hour` | tinyint | yes |  | Hour the shift ends (0 to 23). |

### `dwh.dim_product`

Products. **Grain:** product. **Rows after a full load of the sample data:** 9.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `product_key` | int | no | PK | Surrogate key. `-1` = Unknown (used when the source has no product). |
| `product_code` | varchar(20) | no |  | Business code (`P01` to `P08`). Unique. |
| `product_name` | nvarchar(100) | no |  | Name of the product. |
| `line_code` | varchar(20) | no |  | Line that makes the product. Used to give a sales order its `line_key`. |
| `ideal_cycle_sec` | int | yes |  | Ideal (fastest sustainable) seconds per unit. Master value used by rule P07 when a production row has a cycle time of 0. |
| `unit_cost` | decimal(10,2) | yes |  | Standard cost of one unit. |

### `dwh.dim_customer`

Customers. **Grain:** customer. **Rows after a full load of the sample data:** 16.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `customer_key` | int | no | PK | Surrogate key. `-1` = Unknown (used when an order has no customer, rule S02). |
| `customer_code` | varchar(20) | no |  | Business code (`C01` to `C15`). Unique. |
| `customer_name` | nvarchar(100) | no |  | Name of the customer (fictional). |
| `region` | nvarchar(50) | yes |  | Region of the customer (province). |

### `dwh.dim_stop_reason`

Reasons for a machine stop. **Grain:** stop reason. **Rows after a full load of the sample data:** 12.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `stop_reason_key` | int | no | PK | Surrogate key. `-1` = Unknown (used when the source has no reason, rule D04). |
| `reason_code` | varchar(20) | no |  | Business code (`R01` to `R11`). Unique. |
| `reason_name` | nvarchar(100) | no |  | Name of the stop reason. |
| `category` | varchar(20) | no |  | `Planned`, `Unplanned` or `Unknown`. |
| `is_failure` | bit | no |  | 1 if the reason is a machine failure. Only these stops count in MTBF and MTTR (`R03`, `R04`, `R11`). |

### `dwh.dim_defect_type`

Types of defect. **Grain:** defect type. **Rows after a full load of the sample data:** 9.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `defect_type_key` | int | no | PK | Surrogate key. `-1` = Unknown. |
| `defect_code` | varchar(20) | no |  | Business code (`D01` to `D08`). Unique. |
| `defect_name` | nvarchar(100) | no |  | Name of the defect type. |

### Values of the small dimensions

**Lines:** `L1` Stamping, `L2` Molding, `L3` Welding, `L4` Assembly and Packing.

**Shifts:** `S1` Morning (6:00 to 14:00), `S2` Evening (14:00 to 22:00), `S3` Night (22:00 to 6:00).

**Stop reasons:**

| Code | Name | Category | Failure |
|---|---|---|---|
| `R01` | Changeover | Planned | no |
| `R02` | Planned maintenance | Planned | no |
| `R03` | Mechanical failure | Unplanned | yes |
| `R04` | Electrical failure | Unplanned | yes |
| `R05` | Material shortage | Unplanned | no |
| `R06` | Jam / blockage | Unplanned | no |
| `R07` | Tool change | Planned | no |
| `R08` | Quality adjustment | Unplanned | no |
| `R09` | Operator absence | Unplanned | no |
| `R10` | Waiting for maintenance | Unplanned | no |
| `R11` | Sensor / control fault | Unplanned | yes |

**Defect types:** `D01` Dimensional deviation, `D02` Surface scratch, `D03` Crack, `D04` Weld defect, `D05` Paint defect, `D06` Contamination, `D07` Assembly error, `D08` Other.

**Products:**

| Code | Name | Line | Ideal cycle (s) |
|---|---|---|---:|
| `P01` | Bracket S | L1 | 22 |
| `P02` | Bracket L | L1 | 28 |
| `P03` | Housing A | L2 | 35 |
| `P04` | Housing B | L2 | 40 |
| `P05` | Frame X | L3 | 48 |
| `P06` | Frame Y | L3 | 55 |
| `P07` | Panel M | L4 | 30 |
| `P08` | Panel L | L4 | 38 |

## 4. Fact tables

### `dwh.fact_production`

Shift production: time and counts. **Grain:** one machine, one shift, one day. **Rows after a full load of the sample data:** 21,916.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `production_key` | bigint | no | PK | Surrogate key. |
| `date_key` | int | no | FK dim_date | Production day (not the load day). |
| `line_key` | int | no | FK dim_line | Line of the machine on the production day. |
| `machine_key` | int | no | FK dim_machine | Machine version valid on the production day (SCD Type 2 lookup). |
| `shift_key` | int | no | FK dim_shift | Shift, after standardizing the code (rule P03). |
| `product_key` | int | no | FK dim_product | Product made. `-1` when the source has no product (rule P06). |
| `source_record_id` | int | no |  | `record_id` of the source file. Unique: prevents duplicates (rule P01). |
| `planned_minutes` | int | no |  | Planned production minutes of the shift (shift length minus breaks). Always > 0. |
| `run_minutes` | int | no |  | Minutes the machine was running. Between 0 and `planned_minutes` (rule P05). |
| `downtime_minutes` | computed | n/a |  | Computed: `planned_minutes - run_minutes`. |
| `ideal_cycle_sec` | int | yes |  | Ideal seconds per unit. When the source says 0 it is replaced by the product master value (rule P07). Not additive. |
| `ideal_run_minutes` | computed | n/a |  | Computed: `total_count * ideal_cycle_sec / 60`. Additive, so Performance is correct at every level. |
| `total_count` | int | no |  | Units produced. `good_count + scrap_count = total_count` (rule P04). |
| `good_count` | int | no |  | Units that passed quality. |
| `scrap_count` | int | no |  | Units scrapped. |
| `etl_batch_id` | int | no | FK etl_batch | ETL run that loaded (or last updated) this row. Lineage back to `etl.etl_batch`. |
| `source_load_date` | date | no |  | Date the source system delivered the row. Used for the incremental load. For `fact_sales` it is the order's `last_updated_date`. |

### `dwh.fact_downtime`

Machine stop events. **Grain:** one stop event. **Rows after a full load of the sample data:** 58,030.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `downtime_key` | bigint | no | PK | Surrogate key. |
| `date_key` | int | no | FK dim_date | Production day of the stop. |
| `line_key` | int | no | FK dim_line | Line of the machine on that day. |
| `machine_key` | int | no | FK dim_machine | Machine version valid on that day. |
| `shift_key` | int | no | FK dim_shift | Shift of the stop. |
| `stop_reason_key` | int | no | FK dim_stop_reason | Reason of the stop. `-1` when missing (rule D04). |
| `source_event_id` | int | no |  | `event_id` of the source file. Unique (rule D01). |
| `stop_start` | datetime2(0) | no |  | Start of the stop. |
| `stop_end` | datetime2(0) | no |  | End of the stop. Never before `stop_start`. |
| `duration_min` | int | no |  | Duration in minutes. Always > 0 (rule D03). |
| `etl_batch_id` | int | no | FK etl_batch | ETL run that loaded (or last updated) this row. Lineage back to `etl.etl_batch`. |
| `source_load_date` | date | no |  | Date the source system delivered the row. Used for the incremental load. For `fact_sales` it is the order's `last_updated_date`. |

### `dwh.fact_defect`

Defects by type. **Grain:** one defect type, one machine, one shift, one day. **Rows after a full load of the sample data:** 122,550.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `defect_key` | bigint | no | PK | Surrogate key. |
| `date_key` | int | no | FK dim_date | Production day of the defect. |
| `line_key` | int | no | FK dim_line | Line of the machine on that day. |
| `machine_key` | int | no | FK dim_machine | Machine version valid on that day. |
| `shift_key` | int | no | FK dim_shift | Shift of the defect. |
| `product_key` | int | no | FK dim_product | Product, taken from the `fact_production` row of the same day, machine and shift (the defect file has no product). `-1` if there is no such row (rule Q03). |
| `defect_type_key` | int | no | FK dim_defect_type | Type of the defect. |
| `source_defect_id` | int | no |  | `defect_id` of the source file. Unique (rule Q01). |
| `defect_qty` | int | no |  | Number of defective units. Never negative (rule Q05). |
| `etl_batch_id` | int | no | FK etl_batch | ETL run that loaded (or last updated) this row. Lineage back to `etl.etl_batch`. |
| `source_load_date` | date | no |  | Date the source system delivered the row. Used for the incremental load. For `fact_sales` it is the order's `last_updated_date`. |

### `dwh.fact_sales`

Customer orders (accumulating snapshot). **Grain:** one order. **Rows after a full load of the sample data:** 7,097.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `sales_key` | bigint | no | PK | Surrogate key. |
| `order_date_key` | int | no | FK dim_date | Date the order was placed. |
| `promised_date_key` | int | no | FK dim_date | Date promised to the customer. |
| `delivery_date_key` | int | no | FK dim_date | Date delivered. `-1` while the order is not delivered. |
| `line_key` | int | no | FK dim_line | Line of the ordered product. |
| `customer_key` | int | no | FK dim_customer | Customer. `-1` when missing (rule S02). |
| `product_key` | int | no | FK dim_product | Ordered product. |
| `source_order_id` | varchar(20) | no |  | `order_id` of the source file, for example `SO000123`. Unique. |
| `order_status` | varchar(20) | no |  | `Open`, `Delivered` or `Cancelled`. Changes over time: the row is updated by MERGE. |
| `qty_ordered` | int | no |  | Units ordered. Always > 0. |
| `qty_delivered` | int | no |  | Units delivered. 0 for Open and Cancelled orders; can be lower than `qty_ordered` (short delivery). |
| `unit_price` | decimal(10,2) | no |  | Price per unit on this order. |
| `order_amount` | computed | n/a |  | Computed: `qty_ordered * unit_price`. |
| `delivered_amount` | computed | n/a |  | Computed: `qty_delivered * unit_price`. |
| `days_late` | int | yes |  | `delivery date - promised date`. Negative = early. NULL until delivered. |
| `is_on_time` | bit | yes |  | 1 if delivered on or before the promised date, 0 if later, NULL until delivered. |
| `etl_batch_id` | int | no | FK etl_batch | ETL run that loaded (or last updated) this row. Lineage back to `etl.etl_batch`. |
| `source_load_date` | date | no |  | Date the source system delivered the row. Used for the incremental load. For `fact_sales` it is the order's `last_updated_date`. |

## 5. Public dataset branch (`dwh` schema, not related to the plant tables)

### `dwh.dim_product_type`

Quality variants of the public dataset. **Grain:** quality variant. **Rows after a full load of the sample data:** 4.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `product_type_key` | int | no | PK | Surrogate key. `-1` = Unknown. |
| `type_code` | varchar(10) | no |  | Quality variant of the product in the public dataset: `L` low, `M` medium, `H` high. |
| `type_name` | nvarchar(50) | no |  | Name of the variant. |

### `dwh.fact_machine_reading`

Sensor readings and failure labels of the public AI4I 2020 dataset. **Grain:** one reading (one row of the file). **Rows after a full load of the sample data:** 10,000.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `reading_key` | bigint | no | PK | Surrogate key. |
| `source_udi` | int | no |  | `UDI` of the file (1 to 10,000). Unique (rule A01). |
| `product_id` | varchar(20) | no |  | `Product ID` of the file, for example `M14860`. Its first letter equals the type. |
| `product_type_key` | int | no | FK dim_product_type | Quality variant of the product. |
| `air_temperature_k` | decimal(6,1) | no |  | Air temperature in kelvin. |
| `process_temperature_k` | decimal(6,1) | no |  | Process temperature in kelvin. |
| `rotational_speed_rpm` | int | no |  | Rotational speed in revolutions per minute. |
| `torque_nm` | decimal(6,1) | no |  | Torque in newton metres. |
| `tool_wear_min` | int | no |  | Minutes of tool use. |
| `machine_failure` | bit | no |  | The label of the dataset: 1 if the machine failed in this reading. See rule A03: in some rows it disagrees with the failure modes. |
| `twf` | bit | no |  | Tool wear failure flag. |
| `hdf` | bit | no |  | Heat dissipation failure flag. |
| `pwf` | bit | no |  | Power failure flag. |
| `osf` | bit | no |  | Overstrain failure flag. |
| `rnf` | bit | no |  | Random failure flag. |
| `failure_mode_count` | computed | n/a |  | Computed: number of the five failure-mode flags that are 1. |
| `etl_batch_id` | int | no | FK etl_batch | ETL run that loaded (or last updated) this row. Lineage back to `etl.etl_batch`. |

## 6. ETL control tables (`etl` schema)

### `etl.etl_batch`

One row per ETL run. **Grain:** ETL run. **Rows:** one set per ETL run.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `etl_batch_id` | int | no | PK | Surrogate key of the ETL run. |
| `started_at` | datetime2(0) | no |  | Start time. |
| `finished_at` | datetime2(0) | yes |  | End time. NULL while running. |
| `status` | varchar(20) | no |  | `Running`, `Succeeded` or `Failed`. |
| `watermark_date` | date | yes |  | Lowest of the highest load dates of the four sources. The next incremental run starts one day before it. |
| `triggered_by` | nvarchar(128) | yes |  | Login that started the run. |
| `notes` | nvarchar(500) | yes |  | Mode of the run, and the error text when it failed. |

### `etl.dq_rule`

Catalog of data-quality rules. **Grain:** rule. **Rows after a full load of the sample data:** 30.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `rule_code` | varchar(10) | no | PK | Rule code, for example `P02`. Rules are described in `docs/etl_rules.md`. |
| `source_table` | varchar(50) | no |  | Source file the rule applies to, or `ALL`. |
| `rule_name` | varchar(60) | no |  | Short name. |
| `action` | varchar(20) | no |  | `DROPPED`, `CORRECTED`, `REJECTED`, `MAPPED_TO_UNKNOWN` or `INFO`. |
| `description` | nvarchar(300) | no |  | What the rule does. |

### `etl.dq_log`

Rows touched by each rule in each batch. **Grain:** batch and rule. **Rows:** one set per ETL run.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `dq_log_id` | bigint | no | PK | Surrogate key. |
| `etl_batch_id` | int | no | FK etl_batch | ETL run. |
| `rule_code` | varchar(10) | no | FK dq_rule | Rule. |
| `row_count` | int | no |  | Number of rows the rule touched in this batch. Zero is logged too. |
| `logged_at` | datetime2(0) | no |  | Time of the log row. |

### `etl.dq_rejected_rows`

Quarantine of rejected rows. **Grain:** rejected row. **Rows:** one set per ETL run.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `rejected_id` | bigint | no | PK | Surrogate key. |
| `etl_batch_id` | int | no | FK etl_batch | ETL run that rejected the row. |
| `rule_code` | varchar(10) | no | FK dq_rule | Rule that rejected the row. |
| `source_table` | varchar(50) | no |  | Source file. |
| `source_key` | varchar(50) | no |  | `record_id`, `event_id`, `defect_id` or `order_id` of the rejected row. |
| `row_payload` | nvarchar(1000) | no |  | The original row as text, fields separated by `|`. |
| `logged_at` | datetime2(0) | no |  | Time of the log row. |

### `etl.reconciliation`

Row balance per source file and batch. **Grain:** batch and source file. **Rows:** one set per ETL run.

| Column | Type | Null | Key | Description |
|---|---|---|---|---|
| `reconciliation_id` | int | no | PK | Surrogate key. |
| `etl_batch_id` | int | no | FK etl_batch | ETL run. |
| `source_table` | varchar(50) | no |  | Source file. |
| `source_rows` | int | no |  | Rows read from staging in this batch. |
| `duplicates_dropped` | int | no |  | Rows dropped as duplicates (P01, D01, Q01, S01). |
| `rejected_rows` | int | no |  | Rows quarantined. |
| `loaded_rows` | int | no |  | Rows that reached the warehouse. For `raw_sales_orders` this counts the rows that went into the MERGE (inserted, updated and unchanged). |
| `difference` | computed | n/a |  | Computed: `source_rows - duplicates_dropped - rejected_rows - loaded_rows`. Must be 0, otherwise the ETL fails. |

## 7. Staging and source files (`stg` schema)

Staging tables are exact copies of the source files. **Every column is `VARCHAR(100)` and nullable**, nothing is typed or cleaned there. An SSIS package truncates and reloads each table on every run. The column names are the column names of the file.

| Source file (`data/raw`) | Staging table | Loads into | Key column | Incremental column |
|---|---|---|---|---|
| `raw_production.csv` | `stg.raw_production` | `fact_production` | `record_id` | `source_load_date` |
| `raw_downtime_events.csv` | `stg.raw_downtime_events` | `fact_downtime` | `event_id` | `source_load_date` |
| `raw_quality_defects.csv` | `stg.raw_quality_defects` | `fact_defect` | `defect_id` | `source_load_date` |
| `raw_sales_orders.csv` | `stg.raw_sales_orders` | `fact_sales` | `order_id` | `last_updated_date` |

| Master data file (`data/reference`) | Staging table | Loads into |
|---|---|---|
| `ref_lines.csv` | `stg.ref_lines` | `dim_line` |
| `ref_machines.csv` | `stg.ref_machines` | `dim_machine` |
| `ref_shifts.csv` | `stg.ref_shifts` | `dim_shift` |
| `ref_products.csv` | `stg.ref_products` | `dim_product` |
| `ref_customers.csv` | `stg.ref_customers` | `dim_customer` |
| `ref_stop_reasons.csv` | `stg.ref_stop_reasons` | `dim_stop_reason` |
| `ref_defect_types.csv` | `stg.ref_defect_types` | `dim_defect_type` |

| Public dataset file (`data/real`) | Staging table | Loads into | Key column |
|---|---|---|---|
| `ai4i2020.csv` (header row skipped, columns by position) | `stg.raw_ai4i` | `fact_machine_reading` | `UDI` |

`dim_date` is not loaded from a file. It is generated by `scripts/generate_dim_date.py` and loaded once by `sql/03_load_dim_date.sql`.

The cleaning and rejection rules that move a staging row to the warehouse are in [etl_rules.md](etl_rules.md). Rule codes start with `P` (production), `D` (downtime), `Q` (quality), `S` (sales) and `G` (all files).

## 8. KPI definitions

These are the business definitions. They are implemented once, as measures in the semantic model (milestone v0.5), so that every report shows the same number. Each KPI is built from additive columns, so it is correct at any level: line, machine, shift, month or total.

| KPI | Definition | Built from |
|---|---|---|
| Availability | `SUM(run_minutes) / SUM(planned_minutes)` | `fact_production` |
| Performance | `SUM(ideal_run_minutes) / SUM(run_minutes)` | `fact_production` |
| Quality rate | `SUM(good_count) / SUM(total_count)` | `fact_production` |
| **OEE** | Availability x Performance x Quality rate | `fact_production` |
| Scrap rate | `SUM(scrap_count) / SUM(total_count)` | `fact_production` |
| Downtime minutes (shift view) | `SUM(downtime_minutes)` | `fact_production` |
| Downtime minutes (event view) | `SUM(duration_min)`, split by reason for the Pareto chart | `fact_downtime` |
| MTBF | `SUM(run_minutes) / number of failure stops` (stops with `dim_stop_reason.is_failure = 1`) | `fact_production`, `fact_downtime` |
| MTTR | `SUM(duration_min) / number of failure stops` (failure stops only) | `fact_downtime` |
| Defects per product or type | `SUM(defect_qty)` | `fact_defect` |
| On-time delivery rate | Orders with `is_on_time = 1` divided by orders with `is_on_time` not NULL | `fact_sales` |
| Average days late | Average of `days_late` over delivered orders | `fact_sales` |
| Fill rate | `SUM(qty_delivered) / SUM(qty_ordered)` over orders that are not `Cancelled` | `fact_sales` |
| Sales amount | `SUM(order_amount)`; delivered amount `SUM(delivered_amount)` | `fact_sales` |
| Failure rate (public dataset) | `SUM(machine_failure) / COUNT(*)`. About 3.4% of readings, so accuracy alone is a misleading metric for a failure model. | `fact_machine_reading` |

Notes:

- The shift view and the event view of downtime come from two different source files, so their totals can differ slightly. Reports use the event view to explain *why* the machine stopped and the shift view for OEE.
- In the public dataset the label `machine_failure` and the five failure-mode flags disagree in some rows (rule A03, 27 rows: 9 failures without a mode and 18 rows with a mode but no failure). The rows are loaded as they are in the source. Analyses must choose one definition of "failure" and say which.
- Rows loaded with the Unknown member (`-1`) stay in the totals. For example, a production row without a product counts in OEE, and appears as "Unknown" when the report is split by product.
- The exact formulas (including how an empty denominator is handled) are fixed when the measures are written in v0.5, and this table is updated if anything changes.

## 9. Keeping this document correct

The column tables are generated from `sql/01_create_dimensions.sql`, `sql/02_create_facts.sql` and `sql/07_create_etl_control.sql` and `sql/13_create_ai4i_objects.sql` by `scripts/build_data_dictionary.py`. When a column is added or changed, run the script and commit the result together with the SQL change:

```bash
python scripts/build_data_dictionary.py
```
