#!/usr/bin/env python3
"""
Builds docs/data_dictionary.md.

The column lists (name, type, nullability, keys) are read from the CREATE TABLE statements in
sql/01_create_dimensions.sql, sql/02_create_facts.sql and sql/07_create_etl_control.sql, so they
cannot drift from the database. The descriptions are written by hand in DESCRIPTIONS below.
The script stops with an error if a column has no description.

Usage (from the repository root):
    python scripts/build_data_dictionary.py
"""

import csv
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SQL_FILES = [
    ROOT / "sql" / "01_create_dimensions.sql",
    ROOT / "sql" / "02_create_facts.sql",
    ROOT / "sql" / "07_create_etl_control.sql",
]
REF = ROOT / "data" / "reference"
OUT = ROOT / "docs" / "data_dictionary.md"


def read_text(path):
    """Read a SQL file saved by SSMS or an editor: UTF-16, UTF-8 (with or without BOM) or Windows-1252."""
    raw = Path(path).read_bytes()
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        text = raw.decode("utf-16")
    else:
        try:
            text = raw.decode("utf-8-sig")
        except UnicodeDecodeError:
            text = raw.decode("cp1252")
    return text.replace("\r\n", "\n")


def parse(files):
    tables = {}
    for f in files:
        s = read_text(f)
        for m in re.finditer(r"CREATE TABLE ([\w\.]+) \((.*?)\n\);", s, re.S):  # noqa: FURB167
            name, body = m.group(1), m.group(2)
            cols = []
            pk = None  # noqa: F841
            for line in body.split("\n"):
                line = line.strip().rstrip(",")
                if not line or line.startswith("--"):
                    continue
                if line.startswith("CONSTRAINT") or line.startswith("PRIMARY"):  # noqa: PIE810
                    continue
                if line.startswith("AND "):
                    continue
                mm = re.match(
                    r"\[?(\w+)\]?\s+(AS \(.*?\)( PERSISTED)?|[A-Z]+\d*(?:\(\d+(?:,\s*\d+)?\))?)(.*)",
                    line,
                )
                if not mm:
                    print("UNPARSED", name, line, file=sys.stderr)
                    continue
                cname, ctype, _, rest = mm.groups()
                comment = ""
                if "--" in rest:
                    rest, comment = rest.split("--", 1)
                if ctype.startswith("AS"):
                    cols.append(
                        dict(  # noqa: C408
                            name=cname,
                            type="computed",
                            nullable=None,
                            computed=ctype[3:].replace(" PERSISTED", "").strip(),
                            comment=comment.strip(),
                        )
                    )
                else:
                    cols.append(
                        dict(  # noqa: C408
                            name=cname,
                            type=ctype,
                            nullable=(
                                "NOT NULL" not in rest and "IDENTITY" not in rest
                            ),
                            identity="IDENTITY" in rest,
                            comment=comment.strip(),
                        )
                    )
            tables[name] = cols
    return tables


T = parse(SQL_FILES)

FK = {
    "date_key": "dim_date",
    "order_date_key": "dim_date",
    "promised_date_key": "dim_date",
    "delivery_date_key": "dim_date",
    "line_key": "dim_line",
    "machine_key": "dim_machine",
    "shift_key": "dim_shift",
    "product_key": "dim_product",
    "customer_key": "dim_customer",
    "stop_reason_key": "dim_stop_reason",
    "defect_type_key": "dim_defect_type",
}

# description per (table, column); '*' = any table
DESCRIPTIONS = {
    (
        "*",
        "etl_batch_id",
    ): "ETL run that loaded (or last updated) this row. Lineage back to `etl.etl_batch`.",
    (
        "*",
        "source_load_date",
    ): "Date the source system delivered the row. Used for the incremental load. For `fact_sales` it is the order's `last_updated_date`.",
    # dim_date
    (
        "dim_date",
        "date_key",
    ): "Smart key `yyyymmdd`, for example `20260315`. `-1` = Unknown date.",
    ("dim_date", "full_date"): "Calendar date (Gregorian).",
    ("dim_date", "year"): "Gregorian year.",
    ("dim_date", "quarter"): "Gregorian quarter, 1 to 4.",
    ("dim_date", "month_number"): "Gregorian month, 1 to 12.",
    ("dim_date", "month_name"): "English month name.",
    ("dim_date", "day_of_month"): "Day of the Gregorian month.",
    ("dim_date", "day_of_week_number"): "Plant calendar: 1 = Saturday ... 7 = Friday.",
    ("dim_date", "day_name"): "English day name.",
    ("dim_date", "iso_week"): "ISO week number.",
    ("dim_date", "is_weekend"): "1 on Friday (the plant's weekend).",
    (
        "dim_date",
        "is_holiday",
    ): "1 on the fixed solar-calendar public holidays (1-4, 12 and 13 Farvardin, 14 and 15 Khordad, 22 Bahman). Religious holidays that depend on the lunar calendar are not included.",
    ("dim_date", "jalali_year"): "Jalali (Persian) year.",
    ("dim_date", "jalali_month_number"): "Jalali month, 1 to 12.",
    ("dim_date", "jalali_month_name"): "Jalali month name (transliterated).",
    ("dim_date", "jalali_day"): "Day of the Jalali month.",
    (
        "dim_date",
        "jalali_year_month",
    ): "Jalali year and month as text, for example `1405-01`. Sorts correctly.",
    # dim_line
    ("dim_line", "line_key"): "Surrogate key. `-1` = Unknown.",
    ("dim_line", "line_code"): "Business code (`L1` to `L4`). Unique.",
    ("dim_line", "line_name"): "Name of the production line.",
    # dim_machine
    (
        "dim_machine",
        "machine_key",
    ): "Surrogate key. One row per machine **version** (SCD Type 2). `-1` = Unknown.",
    (
        "dim_machine",
        "machine_code",
    ): "Business code (`M01` to `M12`). Not unique alone: one machine can have several versions.",
    ("dim_machine", "machine_name"): "Name of the machine.",
    (
        "dim_machine",
        "line_code",
    ): "Line the machine belongs to in this version. Descriptive attribute, not a relationship; facts carry their own `line_key`.",
    ("dim_machine", "install_year"): "Year the machine was installed.",
    (
        "dim_machine",
        "valid_from",
    ): "First day this version is valid. `1900-01-01` for the first version of a machine.",
    (
        "dim_machine",
        "valid_to",
    ): "Day this version stops being valid (exclusive). `9999-12-31` for the current version. A fact is matched with `valid_from <= date < valid_to`.",
    ("dim_machine", "is_current"): "1 for the current version of the machine.",
    # dim_shift
    ("dim_shift", "shift_key"): "Surrogate key. `-1` = Unknown.",
    ("dim_shift", "shift_code"): "Business code: `S1`, `S2`, `S3`.",
    ("dim_shift", "shift_name"): "Morning, Evening or Night.",
    ("dim_shift", "start_hour"): "Hour the shift starts (0 to 23).",
    ("dim_shift", "end_hour"): "Hour the shift ends (0 to 23).",
    # dim_product
    (
        "dim_product",
        "product_key",
    ): "Surrogate key. `-1` = Unknown (used when the source has no product).",
    ("dim_product", "product_code"): "Business code (`P01` to `P08`). Unique.",
    ("dim_product", "product_name"): "Name of the product.",
    (
        "dim_product",
        "line_code",
    ): "Line that makes the product. Used to give a sales order its `line_key`.",
    (
        "dim_product",
        "ideal_cycle_sec",
    ): "Ideal (fastest sustainable) seconds per unit. Master value used by rule P07 when a production row has a cycle time of 0.",
    ("dim_product", "unit_cost"): "Standard cost of one unit.",
    # dim_customer
    (
        "dim_customer",
        "customer_key",
    ): "Surrogate key. `-1` = Unknown (used when an order has no customer, rule S02).",
    ("dim_customer", "customer_code"): "Business code (`C01` to `C15`). Unique.",
    ("dim_customer", "customer_name"): "Name of the customer (fictional).",
    ("dim_customer", "region"): "Region of the customer (province).",
    # dim_stop_reason
    (
        "dim_stop_reason",
        "stop_reason_key",
    ): "Surrogate key. `-1` = Unknown (used when the source has no reason, rule D04).",
    ("dim_stop_reason", "reason_code"): "Business code (`R01` to `R11`). Unique.",
    ("dim_stop_reason", "reason_name"): "Name of the stop reason.",
    ("dim_stop_reason", "category"): "`Planned`, `Unplanned` or `Unknown`.",
    (
        "dim_stop_reason",
        "is_failure",
    ): "1 if the reason is a machine failure. Only these stops count in MTBF and MTTR (`R03`, `R04`, `R11`).",
    # dim_defect_type
    ("dim_defect_type", "defect_type_key"): "Surrogate key. `-1` = Unknown.",
    ("dim_defect_type", "defect_code"): "Business code (`D01` to `D08`). Unique.",
    ("dim_defect_type", "defect_name"): "Name of the defect type.",
    # fact_production
    ("fact_production", "production_key"): "Surrogate key.",
    ("fact_production", "date_key"): "Production day (not the load day).",
    ("fact_production", "line_key"): "Line of the machine on the production day.",
    (
        "fact_production",
        "machine_key",
    ): "Machine version valid on the production day (SCD Type 2 lookup).",
    ("fact_production", "shift_key"): "Shift, after standardizing the code (rule P03).",
    (
        "fact_production",
        "product_key",
    ): "Product made. `-1` when the source has no product (rule P06).",
    (
        "fact_production",
        "source_record_id",
    ): "`record_id` of the source file. Unique: prevents duplicates (rule P01).",
    (
        "fact_production",
        "planned_minutes",
    ): "Planned production minutes of the shift (shift length minus breaks). Always > 0.",
    (
        "fact_production",
        "run_minutes",
    ): "Minutes the machine was running. Between 0 and `planned_minutes` (rule P05).",
    (
        "fact_production",
        "downtime_minutes",
    ): "Computed: `planned_minutes - run_minutes`.",
    (
        "fact_production",
        "ideal_cycle_sec",
    ): "Ideal seconds per unit. When the source says 0 it is replaced by the product master value (rule P07). Not additive.",
    (
        "fact_production",
        "ideal_run_minutes",
    ): "Computed: `total_count * ideal_cycle_sec / 60`. Additive, so Performance is correct at every level.",
    (
        "fact_production",
        "total_count",
    ): "Units produced. `good_count + scrap_count = total_count` (rule P04).",
    ("fact_production", "good_count"): "Units that passed quality.",
    ("fact_production", "scrap_count"): "Units scrapped.",
    # fact_downtime
    ("fact_downtime", "downtime_key"): "Surrogate key.",
    ("fact_downtime", "date_key"): "Production day of the stop.",
    ("fact_downtime", "line_key"): "Line of the machine on that day.",
    ("fact_downtime", "machine_key"): "Machine version valid on that day.",
    ("fact_downtime", "shift_key"): "Shift of the stop.",
    (
        "fact_downtime",
        "stop_reason_key",
    ): "Reason of the stop. `-1` when missing (rule D04).",
    (
        "fact_downtime",
        "source_event_id",
    ): "`event_id` of the source file. Unique (rule D01).",
    ("fact_downtime", "stop_start"): "Start of the stop.",
    ("fact_downtime", "stop_end"): "End of the stop. Never before `stop_start`.",
    ("fact_downtime", "duration_min"): "Duration in minutes. Always > 0 (rule D03).",
    # fact_defect
    ("fact_defect", "defect_key"): "Surrogate key.",
    ("fact_defect", "date_key"): "Production day of the defect.",
    ("fact_defect", "line_key"): "Line of the machine on that day.",
    ("fact_defect", "machine_key"): "Machine version valid on that day.",
    ("fact_defect", "shift_key"): "Shift of the defect.",
    (
        "fact_defect",
        "product_key",
    ): "Product, taken from the `fact_production` row of the same day, machine and shift (the defect file has no product). `-1` if there is no such row (rule Q03).",
    ("fact_defect", "defect_type_key"): "Type of the defect.",
    (
        "fact_defect",
        "source_defect_id",
    ): "`defect_id` of the source file. Unique (rule Q01).",
    (
        "fact_defect",
        "defect_qty",
    ): "Number of defective units. Never negative (rule Q05).",
    # fact_sales
    ("fact_sales", "sales_key"): "Surrogate key.",
    ("fact_sales", "order_date_key"): "Date the order was placed.",
    ("fact_sales", "promised_date_key"): "Date promised to the customer.",
    (
        "fact_sales",
        "delivery_date_key",
    ): "Date delivered. `-1` while the order is not delivered.",
    ("fact_sales", "line_key"): "Line of the ordered product.",
    ("fact_sales", "customer_key"): "Customer. `-1` when missing (rule S02).",
    ("fact_sales", "product_key"): "Ordered product.",
    (
        "fact_sales",
        "source_order_id",
    ): "`order_id` of the source file, for example `SO000123`. Unique.",
    (
        "fact_sales",
        "order_status",
    ): "`Open`, `Delivered` or `Cancelled`. Changes over time: the row is updated by MERGE.",
    ("fact_sales", "qty_ordered"): "Units ordered. Always > 0.",
    (
        "fact_sales",
        "qty_delivered",
    ): "Units delivered. 0 for Open and Cancelled orders; can be lower than `qty_ordered` (short delivery).",
    ("fact_sales", "unit_price"): "Price per unit on this order.",
    ("fact_sales", "order_amount"): "Computed: `qty_ordered * unit_price`.",
    ("fact_sales", "delivered_amount"): "Computed: `qty_delivered * unit_price`.",
    (
        "fact_sales",
        "days_late",
    ): "`delivery date - promised date`. Negative = early. NULL until delivered.",
    (
        "fact_sales",
        "is_on_time",
    ): "1 if delivered on or before the promised date, 0 if later, NULL until delivered.",
    # etl
    ("etl_batch", "etl_batch_id"): "Surrogate key of the ETL run.",
    ("etl_batch", "started_at"): "Start time.",
    ("etl_batch", "finished_at"): "End time. NULL while running.",
    ("etl_batch", "status"): "`Running`, `Succeeded` or `Failed`.",
    (
        "etl_batch",
        "watermark_date",
    ): "Lowest of the highest load dates of the four sources. The next incremental run starts one day before it.",
    ("etl_batch", "triggered_by"): "Login that started the run.",
    ("etl_batch", "notes"): "Mode of the run, and the error text when it failed.",
    (
        "dq_rule",
        "rule_code",
    ): "Rule code, for example `P02`. Rules are described in `docs/etl_rules.md`.",
    ("dq_rule", "source_table"): "Source file the rule applies to, or `ALL`.",
    ("dq_rule", "rule_name"): "Short name.",
    (
        "dq_rule",
        "action",
    ): "`DROPPED`, `CORRECTED`, `REJECTED`, `MAPPED_TO_UNKNOWN` or `INFO`.",
    ("dq_rule", "description"): "What the rule does.",
    ("dq_log", "dq_log_id"): "Surrogate key.",
    ("dq_log", "etl_batch_id"): "ETL run.",
    ("dq_log", "rule_code"): "Rule.",
    (
        "dq_log",
        "row_count",
    ): "Number of rows the rule touched in this batch. Zero is logged too.",
    ("dq_log", "logged_at"): "Time of the log row.",
    ("dq_rejected_rows", "rejected_id"): "Surrogate key.",
    ("dq_rejected_rows", "etl_batch_id"): "ETL run that rejected the row.",
    ("dq_rejected_rows", "rule_code"): "Rule that rejected the row.",
    ("dq_rejected_rows", "source_table"): "Source file.",
    (
        "dq_rejected_rows",
        "source_key",
    ): "`record_id`, `event_id`, `defect_id` or `order_id` of the rejected row.",
    (
        "dq_rejected_rows",
        "row_payload",
    ): "The original row as text, fields separated by `|`.",
    ("dq_rejected_rows", "logged_at"): "Time of the log row.",
    ("reconciliation", "reconciliation_id"): "Surrogate key.",
    ("reconciliation", "etl_batch_id"): "ETL run.",
    ("reconciliation", "source_table"): "Source file.",
    ("reconciliation", "source_rows"): "Rows read from staging in this batch.",
    (
        "reconciliation",
        "duplicates_dropped",
    ): "Rows dropped as duplicates (P01, D01, Q01, S01).",
    ("reconciliation", "rejected_rows"): "Rows quarantined.",
    (
        "reconciliation",
        "loaded_rows",
    ): "Rows that reached the warehouse. For `raw_sales_orders` this counts the rows that went into the MERGE (inserted, updated and unchanged).",
    (
        "reconciliation",
        "difference",
    ): "Computed: `source_rows - duplicates_dropped - rejected_rows - loaded_rows`. Must be 0, otherwise the ETL fails.",
}

PURPOSE = {
    "dim_date": (
        "Calendar, Gregorian and Jalali",
        "Date, one row per day plus Unknown",
        "1,462",
    ),
    "dim_line": ("Production lines", "Line", "5"),
    "dim_machine": ("Machines with history (SCD Type 2)", "Machine version", "13"),
    "dim_shift": ("Shifts", "Shift", "4"),
    "dim_product": ("Products", "Product", "9"),
    "dim_customer": ("Customers", "Customer", "16"),
    "dim_stop_reason": ("Reasons for a machine stop", "Stop reason", "12"),
    "dim_defect_type": ("Types of defect", "Defect type", "9"),
    "fact_production": (
        "Shift production: time and counts",
        "One machine, one shift, one day",
        "21,916",
    ),
    "fact_downtime": ("Machine stop events", "One stop event", "58,030"),
    "fact_defect": (
        "Defects by type",
        "One defect type, one machine, one shift, one day",
        "122,550",
    ),
    "fact_sales": ("Customer orders (accumulating snapshot)", "One order", "7,097"),
    "etl_batch": ("One row per ETL run", "ETL run", "grows"),
    "dq_rule": ("Catalog of data-quality rules", "Rule", "27"),
    "dq_log": ("Rows touched by each rule in each batch", "Batch and rule", "grows"),
    "dq_rejected_rows": ("Quarantine of rejected rows", "Rejected row", "grows"),
    "reconciliation": (
        "Row balance per source file and batch",
        "Batch and source file",
        "grows",
    ),
}


def typ(c):
    if c["type"] == "computed":
        return "computed"
    return c["type"].lower().replace(" ", "")


def key(t, c):
    n = c["name"]
    k = []
    if (
        c.get("identity")
        or (t == "dim_date" and n == "date_key")
        or (t == "dq_rule" and n == "rule_code")
    ):
        k.append("PK")
    if t.startswith("fact_") and n in FK:
        k.append("FK " + FK[n])
    if n == "etl_batch_id" and t != "etl_batch":
        k.append("FK etl_batch")
    if (
        t == "dq_log"
        and n == "rule_code"
        or t == "dq_rejected_rows"
        and n == "rule_code"
    ):
        k.append("FK dq_rule")
    return ", ".join(k)


def null(c):
    if c["type"] == "computed":
        return "n/a"
    return "yes" if c["nullable"] else "no"


def table_md(full):
    sch, t = full.split(".")  # noqa: RUF059
    out = [f"### `{full}`\n"]
    p = PURPOSE[t]
    grain = (
        p[1] if p[1][:2] == "ET" or p[1][1:2].isupper() else p[1][0].lower() + p[1][1:]
    )
    rows = (
        "**Rows:** one set per ETL run."
        if p[2] == "grows"
        else f"**Rows after a full load of the sample data:** {p[2]}."
    )
    out.append(f"{p[0]}. **Grain:** {grain}. {rows}\n")
    out.append("| Column | Type | Null | Key | Description |\n|---|---|---|---|---|")
    missing = []
    for c in T[full]:
        d = DESCRIPTIONS.get((t, c["name"])) or DESCRIPTIONS.get(("*", c["name"]))
        if not d:
            missing.append((t, c["name"]))
            d = "?"
        out.append(f"| `{c['name']}` | {typ(c)} | {null(c)} | {key(t, c)} | {d} |")
    return "\n".join(out) + "\n", missing


def values_block():
    def rd(f):
        return list(csv.DictReader(open(REF / f, encoding="utf-8")))

    L = []
    L.append(
        "**Lines:** "
        + ", ".join(f"`{r['line_code']}` {r['line_name']}" for r in rd("ref_lines.csv"))
        + ".\n"
    )
    L.append(
        "**Shifts:** "
        + ", ".join(
            f"`{r['shift_code']}` {r['shift_name']} ({r['start_hour']}:00 to {r['end_hour']}:00)"
            for r in rd("ref_shifts.csv")
        )
        + ".\n"
    )
    L.append(
        "**Stop reasons:**\n\n| Code | Name | Category | Failure |\n|---|---|---|---|"
    )
    for r in rd("ref_stop_reasons.csv"):
        L.append(
            f"| `{r['reason_code']}` | {r['reason_name']} | {r['category']} | {'yes' if r['is_failure'] == '1' else 'no'} |"
        )
    L.append(
        "\n**Defect types:** "
        + ", ".join(
            f"`{r['defect_code']}` {r['defect_name']}"
            for r in rd("ref_defect_types.csv")
        )
        + ".\n"
    )
    L.append(
        "**Products:**\n\n| Code | Name | Line | Ideal cycle (s) |\n|---|---|---|---:|"
    )
    for r in rd("ref_products.csv"):
        L.append(
            f"| `{r['product_code']}` | {r['product_name']} | {r['line_code']} | {r['ideal_cycle_sec']} |"
        )
    return "\n".join(L) + "\n"


HEAD = """# Data Dictionary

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
| etl | `etl_batch`, `dq_rule`, `dq_log`, `dq_rejected_rows`, `reconciliation` | Control of the ETL and data-quality evidence | Run, rule, rejected row |
| stg | `raw_*`, `ref_*` | Exact text copy of the source files | One file row |

Relationships: every fact table points to the dimensions with the `*_key` columns (`fact_sales` uses `dim_date` three times: order, promised and delivery date). Each fact also points to `etl.etl_batch`. The diagram is in [data_model.md](data_model.md).

"""

TAIL = """## 6. Staging and source files (`stg` schema)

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

`dim_date` is not loaded from a file. It is generated by `scripts/generate_dim_date.py` and loaded once by `sql/03_load_dim_date.sql`.

The cleaning and rejection rules that move a staging row to the warehouse are in [etl_rules.md](etl_rules.md). Rule codes start with `P` (production), `D` (downtime), `Q` (quality), `S` (sales) and `G` (all files).

## 7. KPI definitions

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

Notes:

- The shift view and the event view of downtime come from two different source files, so their totals can differ slightly. Reports use the event view to explain *why* the machine stopped and the shift view for OEE.
- Rows loaded with the Unknown member (`-1`) stay in the totals. For example, a production row without a product counts in OEE, and appears as "Unknown" when the report is split by product.
- The exact formulas (including how an empty denominator is handled) are fixed when the measures are written in v0.5, and this table is updated if anything changes.

## 8. Keeping this document correct

The column tables are generated from `sql/01_create_dimensions.sql`, `sql/02_create_facts.sql` and `sql/07_create_etl_control.sql` by `scripts/build_data_dictionary.py`. When a column is added or changed, run the script and commit the result together with the SQL change:

```bash
python scripts/build_data_dictionary.py
```
"""


def main():
    missing = []
    parts = [HEAD, "## 3. Dimensions\n"]
    for t in [
        "dim_date",
        "dim_line",
        "dim_machine",
        "dim_shift",
        "dim_product",
        "dim_customer",
        "dim_stop_reason",
        "dim_defect_type",
    ]:
        md, m = table_md("dwh." + t)
        parts.append(md)
        missing += m
    parts.append("### Values of the small dimensions\n\n" + values_block())
    parts.append("## 4. Fact tables\n")
    for t in ["fact_production", "fact_downtime", "fact_defect", "fact_sales"]:
        md, m = table_md("dwh." + t)
        parts.append(md)
        missing += m
    parts.append("## 5. ETL control tables (`etl` schema)\n")
    for t in ["etl_batch", "dq_rule", "dq_log", "dq_rejected_rows", "reconciliation"]:
        md, m = table_md("etl." + t)
        parts.append(md)
        missing += m
    parts.append(TAIL)
    if missing:
        sys.exit("No description for: " + ", ".join(f"{t}.{c}" for t, c in missing))
    OUT.write_text("\n".join(parts), encoding="utf-8")
    print(f"Wrote {OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
