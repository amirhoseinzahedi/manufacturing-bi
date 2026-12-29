# Data Model: Star Schema

Design of the data warehouse (`dwh` schema) for the Manufacturing Performance BI project.
Every table and column below traces back to a requirement in [requirements.md](requirements.md).

## 1. Design principles

| Principle | Decision |
|---|---|
| Modeling style | Kimball star schema: 4 fact tables, 8 conformed dimensions |
| Grain first | The grain of every fact table is fixed before columns are chosen (section 3) |
| Keys | Every dimension has an integer **surrogate key** (`*_key`). Business codes (`machine_code`) are kept as attributes. |
| Unknown members | Every dimension has a row with key `-1` ("Unknown"). Missing or invalid codes map to it, so no fact row is lost and nothing is silently dropped. |
| Dates | One `dim_date` with `date_key` = `yyyymmdd`. It contains both Gregorian and Persian (Jalali) calendars. |
| Measures | Facts store **additive** measures (minutes, counts, amounts). Ratios (OEE, scrap rate, OTD) are never stored. They are calculated in DAX so they aggregate correctly at any level. |
| Line on every fact | Every fact has `line_key`. This gives one clean path `dim_line -> fact` for Row-Level Security: a line manager sees only their own line. |
| Lineage | Every fact has `source_*_id`, `etl_batch_id` and `source_load_date`, so each row can be traced back to its source file and load. |

## 2. Diagram

Overview (dimensions on the left, fact tables on the right):

![Star schema](data_model.png)

The ER diagram below shows keys, relationships and a few key measures only. All columns are listed in sections 3 and 4.

```mermaid
erDiagram
    dim_date ||--o{ fact_production : "date_key"
    dim_date ||--o{ fact_downtime : "date_key"
    dim_date ||--o{ fact_defect : "date_key"
    dim_date ||--o{ fact_sales : "order / promised / delivery date"

    dim_line ||--o{ fact_production : "line_key"
    dim_line ||--o{ fact_downtime : "line_key"
    dim_line ||--o{ fact_defect : "line_key"
    dim_line ||--o{ fact_sales : "line_key"

    dim_machine ||--o{ fact_production : "machine_key"
    dim_machine ||--o{ fact_downtime : "machine_key"
    dim_machine ||--o{ fact_defect : "machine_key"

    dim_shift ||--o{ fact_production : "shift_key"
    dim_shift ||--o{ fact_downtime : "shift_key"
    dim_shift ||--o{ fact_defect : "shift_key"

    dim_product ||--o{ fact_production : "product_key"
    dim_product ||--o{ fact_defect : "product_key"
    dim_product ||--o{ fact_sales : "product_key"

    dim_customer ||--o{ fact_sales : "customer_key"
    dim_stop_reason ||--o{ fact_downtime : "stop_reason_key"
    dim_defect_type ||--o{ fact_defect : "defect_type_key"

    fact_production {
        bigint production_key PK
        int date_key FK
        int line_key FK
        int machine_key FK
        int shift_key FK
        int product_key FK
        int run_minutes
        int total_count
        int good_count
    }
    fact_downtime {
        bigint downtime_key PK
        int date_key FK
        int line_key FK
        int machine_key FK
        int shift_key FK
        int stop_reason_key FK
        int duration_min
    }
    fact_defect {
        bigint defect_key PK
        int date_key FK
        int line_key FK
        int machine_key FK
        int shift_key FK
        int product_key FK
        int defect_type_key FK
        int defect_qty
    }
    fact_sales {
        bigint sales_key PK
        int order_date_key FK
        int promised_date_key FK
        int delivery_date_key FK
        int line_key FK
        int customer_key FK
        int product_key FK
        int qty_ordered
        int qty_delivered
    }

    dim_date {
        int date_key PK
        date full_date
        int jalali_year
    }
    dim_line {
        int line_key PK
        varchar line_name
    }
    dim_machine {
        int machine_key PK
        varchar machine_name
    }
    dim_shift {
        int shift_key PK
        varchar shift_name
    }
    dim_product {
        int product_key PK
        varchar product_name
    }
    dim_customer {
        int customer_key PK
        varchar customer_name
    }
    dim_stop_reason {
        int stop_reason_key PK
        varchar reason_name
    }
    dim_defect_type {
        int defect_type_key PK
        varchar defect_name
    }
```

## 3. Fact tables

### 3.1 `fact_production`
**Grain:** one machine, in one shift, on one production day.
**Serves:** Availability, Performance, Quality, OEE, scrap rate (US-01, US-03).

| Column | Type | Description |
|---|---|---|
| `production_key` | bigint | Surrogate key |
| `date_key`, `line_key`, `machine_key`, `shift_key`, `product_key` | int | Foreign keys |
| `source_record_id` | int | Record id in the source file (lineage; used to prevent duplicates) |
| `planned_minutes` | int | Planned production time of the shift (shift length minus breaks) |
| `run_minutes` | int | Time the machine was actually running |
| `downtime_minutes` | int | `planned_minutes - run_minutes` (stored for convenience) |
| `ideal_cycle_sec` | int | Ideal seconds per unit of the product (non-additive, shown for reference) |
| `ideal_run_minutes` | decimal | `total_count * ideal_cycle_sec / 60`. **Additive**, so Performance = `SUM(ideal_run_minutes) / SUM(run_minutes)` is correct at every level. |
| `total_count` | int | Units produced |
| `good_count` | int | Units that passed quality |
| `scrap_count` | int | Units scrapped (`total_count - good_count`) |
| `etl_batch_id`, `source_load_date` | | Lineage |

### 3.2 `fact_downtime`
**Grain:** one stop event of one machine.
**Serves:** downtime Pareto, MTBF, MTTR (US-02).

| Column | Type | Description |
|---|---|---|
| `downtime_key` | bigint | Surrogate key |
| `date_key`, `line_key`, `machine_key`, `shift_key`, `stop_reason_key` | int | Foreign keys |
| `source_event_id` | int | Event id in the source file |
| `stop_start`, `stop_end` | datetime | Event times |
| `duration_min` | int | Duration of the stop in minutes |
| `etl_batch_id`, `source_load_date` | | Lineage |

Why `fact_production` and `fact_downtime` are separate: they have different grains (a shift record vs. an individual event). Mixing them would repeat shift-level measures on every event and double-count them.

### 3.3 `fact_defect`
**Grain:** one defect type, for one machine, in one shift, on one day.
**Serves:** scrap by defect type and product over time (US-05).

| Column | Type | Description |
|---|---|---|
| `defect_key` | bigint | Surrogate key |
| `date_key`, `line_key`, `machine_key`, `shift_key`, `product_key`, `defect_type_key` | int | Foreign keys. `product_key` is looked up from the matching `fact_production` row, because the source defect file has no product. |
| `source_defect_id` | int | Defect id in the source file |
| `defect_qty` | int | Number of defective units |
| `etl_batch_id`, `source_load_date` | | Lineage |

### 3.4 `fact_sales`
**Grain:** one order line.
**Serves:** on-time delivery, fill rate, sales by customer and product (US-07).

| Column | Type | Description |
|---|---|---|
| `sales_key` | bigint | Surrogate key |
| `order_date_key`, `promised_date_key`, `delivery_date_key` | int | Three foreign keys to `dim_date` (role-playing dimension). `delivery_date_key = -1` while the order is not delivered. |
| `line_key`, `customer_key`, `product_key` | int | Foreign keys. `line_key` comes from the product's line. |
| `source_order_id` | varchar | Order id in the source file |
| `order_status` | varchar | Open, Delivered or Cancelled (degenerate attribute) |
| `qty_ordered`, `qty_delivered` | int | Quantities |
| `unit_price` | decimal | Actual price on this order (can differ from list price by customer) |
| `order_amount` | decimal | `qty_ordered * unit_price` |
| `delivered_amount` | decimal | `qty_delivered * unit_price` |
| `days_late` | int | `delivery_date - promised_date` (negative means early) |
| `is_on_time` | bit | 1 if delivered on or before the promised date, 0 if later, NULL if not delivered |
| `etl_batch_id`, `source_load_date` | | Lineage |

Unlike the other three facts (insert only), an order changes over time (Open becomes Delivered). The ETL therefore **updates** existing rows with a MERGE. This is called an accumulating-snapshot fact.

## 4. Dimensions

| Dimension | Natural key | Rows (approx.) | Notes |
|---|---|---|---|
| `dim_date` | `full_date` | ~730 + unknown | Generated by a script, not loaded from a source. Includes Jalali calendar and holiday flag. Fridays are the weekend, and the plant works Saturday to Thursday. |
| `dim_line` | `line_code` | 4 | Used for Row-Level Security |
| `dim_machine` | `machine_code` | 12 | SCD Type 2 (`valid_from`, `valid_to`, `is_current`). `line_code` is a descriptive attribute only. |
| `dim_shift` | `shift_code` | 3 | Morning, Evening, Night |
| `dim_product` | `product_code` | 8 | `line_code` is a descriptive attribute only. Standard cost and ideal cycle time live here (SCD Type 1). |
| `dim_customer` | `customer_code` | 15 | Region for geographic analysis |
| `dim_stop_reason` | `reason_code` | 11 | `category` = Planned or Unplanned. `is_failure` marks reasons that count as failures in MTBF and MTTR. |
| `dim_defect_type` | `defect_code` | 8 | |

**Relationships in Power BI / SSAS:** all relationships are one-to-many from the dimension to the fact, single direction. `dim_machine` and `dim_product` hold `line_code` only as text. They are **not** related to `dim_line`, which avoids ambiguous filter paths. `fact_sales` has one active relationship to `dim_date` (order date) and two inactive ones (promised and delivery date), activated in DAX with `USERELATIONSHIP`.

## 5. Public dataset branch (kept separate)

The AI4I 2020 Predictive Maintenance dataset is **not** merged into the plant tables, so the project never presents it as data from the fictional plant.

| Table | Grain | Columns |
|---|---|---|
| `fact_machine_reading` | One reading (one row of the source file) | `reading_key`, `source_udi`, `product_id`, `product_type_key`, `air_temperature_k`, `process_temperature_k`, `rotational_speed_rpm`, `torque_nm`, `tool_wear_min`, `machine_failure`, `twf`, `hdf`, `pwf`, `osf`, `rnf`, `failure_mode_count` (computed), `etl_batch_id` |
| `dim_product_type` | One quality variant | `product_type_key`, `type_code` (L, M, H), `type_name` |

Note: the UCI documentation describes this dataset as synthetic data modelled on real predictive-maintenance data. The README states this honestly.

## 6. Supporting objects (outside the star schema)

| Schema | Purpose |
|---|---|
| `stg` | Staging tables: raw copies of the source files, loaded as-is |
| `etl` | Control tables: `etl_batch`, `dq_rule`, `dq_log`, `dq_rejected_rows`, `reconciliation` |
| `dwh` | The star schema in this document |

## 7. Questions and answers (interview preparation)

**Why a star schema and not normalized tables?**
Analytical queries read huge numbers of rows and group them by a few descriptive attributes (line, shift, month). In a star schema every question is the same simple pattern: filter and group by dimension columns, then aggregate one fact table. It needs few joins, so it is fast and easy to understand. Power BI and SSAS Tabular are also designed for this shape, and a business user can see how the model works from the diagram alone. A fully normalized (OLTP) model needs many joins for the same question, and every extra join is a chance for wrong or duplicated numbers.

**Why surrogate keys and not the machine code?**
Source codes are not reliable. In this project the same machine appears as `M07`, `M-07`, `m07` and ` M07 `. A surrogate key is created once, by the warehouse, and never changes. It also allows the "Unknown" member (`-1`), lets one machine have several historical versions (SCD Type 2), keeps the integer joins small and fast, and protects the warehouse if a source system later changes its code format.

**What happens if a machine moves from one line to another?**
Every fact stores `line_key` at load time, so history is preserved without rewriting old rows: past production stays on the old line, new production goes to the new line. In `dim_machine` the ETL uses SCD Type 2. It closes the old row (`valid_to`, `is_current = 0`) and inserts a new row with a new `machine_key` and the new `line_code`. Facts loaded later use the new key and facts loaded earlier keep the old key, so a report of "OEE by line, last year" still shows last year's line structure. A Type 1 overwrite would silently move all historical production to the new line and the numbers of both lines would be wrong.

**Why are ratios like OEE not stored in the fact table?**
A ratio cannot be summed or averaged correctly. The OEE of a line is not the average of its machines' OEE values. It must be rebuilt from additive parts (run minutes, ideal run minutes, good count, total count) at the level where it is displayed. That is why the fact stores additive measures and DAX calculates the ratios.

## 8. Decisions to confirm in later steps

| Open point | Where it is settled |
|---|---|
| Exact formulas of all KPIs (including which stop reasons count as failures) | Data dictionary (`docs/data_dictionary.md`) |
| Data types, constraints and indexes | DDL scripts in `sql/` |
| How rejected rows are quarantined | SSIS design |
