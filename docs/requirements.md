# Business Requirements: Manufacturing Performance BI

| | |
|---|---|
| **Project** | Manufacturing Performance BI |
| **Author** | Amirhosein Zahedi |
| **Status** | Draft v1.0 |
| **Note** | The plant, its data and all names are fictional. |

## 1. Background

A fictional manufacturing plant runs 4 production lines with 3 machines each (12 machines in total) across 3 shifts, 6 days a week. Production, downtime, quality and sales data are stored in separate files exported from different systems.

Management reports are built manually in Excel. The same KPI often has different values in different departments, and nobody can reliably explain why OEE dropped on a given line or why deliveries became late. Data errors (duplicates, missing values, inconsistent codes) are fixed by hand and never documented.

This project builds a single, trusted analytics platform: an integrated data warehouse, standard KPI definitions and dashboards for each audience.

## 2. Goals

1. **One source of truth:** integrate production, downtime, quality and sales data into a single data warehouse.
2. **One definition per KPI:** every KPI has an agreed formula, documented in a data dictionary.
3. **Explain, not just report:** dashboards support drill-down from plant level to line, shift and machine.
4. **Early warning:** detect unusual KPI changes daily, instead of discovering them in the monthly review.
5. **Trustworthy numbers:** every correction made to the source data is logged, and dashboard totals can be reconciled with the source files.

## 3. Personas

| Persona | Role | What they need | Main dashboard pages |
|---|---|---|---|
| **CEO** | Executive | Plant health in one minute: OEE, scrap rate, on-time delivery, trend vs. last year | Executive overview, Sales and delivery |
| **Production manager** | One per line | Why OEE changed, top stop reasons, shift comparison. Sees **only their own line**. | OEE, Downtime, Alerts |
| **Quality manager** | Plant level | Scrap rate by defect type, product and period, and quick detection of sudden changes | Quality and scrap |
| **BI analyst (data owner)** | Builds and maintains the platform | Confidence that the numbers are correct, and visibility into every data-quality fix | Data quality and reconciliation |

## 4. User stories

| ID | Story |
|---|---|
| US-01 | As the CEO, I want one page showing OEE, scrap rate and on-time delivery with year-over-year change, so that I can judge plant health in one minute. |
| US-02 | As a production manager, I want a Pareto chart of stop reasons for my line with drill-down to a single machine, so that maintenance can focus on the biggest losses. |
| US-03 | As a production manager, I want to compare shifts on my line, so that I can find performance gaps between shifts. |
| US-04 | As a production manager, I want to see only my own line's data, so that I am not confused by other lines and sensitive data stays restricted. |
| US-05 | As the quality manager, I want scrap broken down by defect type over time, so that I can detect a sudden change after a material or process change. |
| US-06 | As a manager, I want a daily list of KPIs that moved abnormally, so that I do not have to check every chart. |
| US-07 | As the sales manager, I want to see on-time delivery and fill rate by customer and product, so that I can find where we disappoint customers. |
| US-08 | As the BI analyst, I want a reconciliation page (source vs. warehouse vs. dashboard), so that I can prove the numbers are correct. |

## 5. KPIs

Formal definitions, formulas and owners are written in the data dictionary (`docs/data_dictionary.md`). The KPIs in scope:

| KPI | Short description |
|---|---|
| **Availability** | Share of planned production time in which the machine was actually running |
| **Performance** | Actual output compared with the ideal output at ideal cycle time |
| **Quality** | Share of produced units that are good (first pass) |
| **OEE** | Overall Equipment Effectiveness (Availability × Performance × Quality) |
| **MTBF** | Mean time between failures |
| **MTTR** | Mean time to repair |
| **Scrap rate** | Scrapped units divided by total units produced |
| **Downtime Pareto** | Stop time by reason, ranked, with cumulative percentage |
| **On-time delivery (OTD)** | Share of delivered orders delivered on or before the promised date |
| **Fill rate** | Delivered quantity divided by ordered quantity |
| **Time comparisons** | Year-over-year change, month-to-date, 7-day moving average |

## 6. Data sources

| Source | Format | Grain (one row is...) | Origin |
|---|---|---|---|
| Production | CSV | One machine, in one shift, on one day | Synthetic |
| Downtime events | CSV | One stop event of one machine | Synthetic |
| Quality defects | CSV | One defect type, for one machine, shift and day | Synthetic |
| Sales orders | CSV | One order line | Synthetic |
| Master data (lines, machines, products, customers, stop reasons, defect types, shifts) | CSV | One master record | Synthetic |
| AI4I 2020 Predictive Maintenance (UCI, CC BY 4.0) | CSV | One machine reading | Public dataset |

**Coverage:** 24 months, December 2024 to November 2026.

**Why hybrid data:** no public dataset contains the full plant structure (machines, shifts, stop reasons, deliveries). Synthetic data also lets us inject known problems and verify that the pipeline finds them. The public dataset adds an independent source for machine-failure analysis. It is kept in a separate part of the warehouse and is never presented as data from the fictional plant.

## 7. Data quality expectations

The source files are expected to contain the following problems. The ETL must clean or quarantine each case and write it to a data-quality log.

| Problem | Example | Expected handling |
|---|---|---|
| Duplicate rows | The same production record exported twice | Keep one, log the rest |
| Missing values | Missing product code or stop reason | Map to "Unknown" and log |
| Negative quantities | Negative produced count | Reject and log |
| Inconsistent codes | `M-07`, `m07`, ` M07 ` for machine M07 | Standardize to `M07` |
| Malformed values | Shift code written as `s 3` | Standardize to `S3` |
| Impossible values | Run time longer than planned time, cycle time of zero | Reject and log |
| Late-arriving data | A record for last month arriving weeks later | Load into the correct date, never duplicate |

**Rule:** source rows = loaded rows + rejected rows. The difference must always be explained in the log.

## 8. Out of scope

- Real-time or streaming data
- Production planning and forecasting
- Cost accounting beyond scrap cost
- Integration with live ERP/MES systems (files are used instead)
- Mobile app or paginated (printable) reports

## 9. Acceptance criteria

| ID | Criterion |
|---|---|
| AC-01 | Running the ETL a second time on the same files does not create duplicate rows. |
| AC-02 | For every source file, source row count = loaded rows + rejected rows, and the difference is visible in the data-quality log. |
| AC-03 | Dashboard totals (production, scrap, orders) match SQL query results exactly. |
| AC-04 | A production manager logged in for line L2 sees only line L2 data. |
| AC-05 | Every KPI shown on a dashboard has an entry in the data dictionary. |
| AC-06 | Drill-down works from plant to line, shift and machine without leaving the report. |
| AC-07 | The daily alert list contains the unusual KPI changes that are known to exist in the data. |