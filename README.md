# Manufacturing Performance BI

End-to-end business intelligence platform for a **fictional manufacturing plant**: source files, SSIS ETL, a SQL Server data warehouse (star schema), an SSAS Tabular model and a Power BI dashboard, plus Python anomaly alerts.

**Status:** in progress. The data warehouse and the ETL are done (milestone `v0.4-etl`); the semantic model and the dashboard are next. See the [roadmap](#roadmap).

## The business problem

A plant runs 4 production lines with 12 machines over 3 shifts. Production, downtime, quality and sales data live in separate files. Reports are built by hand in Excel, the same KPI has different values in different departments, and nobody can explain why OEE dropped on one line or why deliveries became late.

This project integrates the data, standardizes the KPIs and delivers dashboards each audience can trust. Requirements, personas and acceptance criteria: [docs/requirements.md](docs/requirements.md).

## Architecture

```
Source files (MES/ERP-like CSV)
    -> SSIS staging packages -> Staging (stg, all text)
    -> etl.usp_run_etl (T-SQL) -> Data Warehouse (dwh, star schema)
    -> SSAS Tabular model -> Power BI (multi-page report, Row-Level Security)

Python: data generation and daily KPI anomaly detection -> alert table in the warehouse
ETL control (etl schema): batches, data-quality log, quarantine of rejected rows, reconciliation
```

## Data model

Kimball star schema: 4 fact tables (production, downtime, defects, sales) and 8 conformed dimensions, with surrogate keys, an "Unknown" member in every dimension, a Jalali (Persian) calendar in the date dimension and a Type 2 history for machines.

![Star schema](docs/data_model.png)

Details, grain of every table and design decisions: [docs/data_model.md](docs/data_model.md).

Every column, every KPI definition and the source-to-warehouse mapping: [docs/data_dictionary.md](docs/data_dictionary.md).

## Data

| Part | Source | Why |
|---|---|---|
| Plant operations (production, downtime, quality, sales) | **Synthetic**, generated with a fixed seed | No public dataset has this full structure. Known data-quality problems are injected on purpose to prove the pipeline finds them. |
| Machine-failure analysis | **Public dataset**: AI4I 2020 Predictive Maintenance (UCI, CC BY 4.0) | An independent, widely known source. UCI describes it as synthetic data modelled on real predictive-maintenance data. |

All plant data is fictional and unrelated to any real company. The public dataset is kept in a separate part of the warehouse and is never presented as plant data. Details: [docs/public_data.md](docs/public_data.md).

## ETL

Staging is loaded by SSIS packages (`ssis/ManufacturingETL`). `Master_ETL.dtsx` runs the staging packages and then one stored procedure, `etl.usp_run_etl`, which cleans the data and loads the warehouse in a single transaction: dimensions first, then the four plant fact tables and the public dataset.

Design points:

- **22 data-quality rules plus 5 added during testing** ([docs/etl_rules.md](docs/etl_rules.md)): duplicates are dropped, code formats are standardized, invalid rows go to a quarantine table, missing values map to the "Unknown" member. Nothing is dropped silently.
- **Reconciliation**: for every source file, `source rows = duplicates + rejected + loaded`. The ETL fails if the difference is not 0.
- **Incremental load** with a watermark and one day of safety overlap. Re-running the same data changes nothing.
- **Failure handling**: a failed run rolls back completely, is marked `Failed` with the error text, and the next run continues from the last successful batch.
- **Slowly changing dimension**: machines keep their history (Type 2). Orders are an accumulating snapshot updated with `MERGE`.
- **Monitoring**: `etl.vw_batch_summary` shows every batch and its reconciliation.

Result of a full load of the generated data:

| Source file | Rows in | Duplicates | Rejected | Loaded |
|---|---:|---:|---:|---:|
| production | 22,070 | 110 | 44 | 21,916 |
| downtime events | 58,320 | 290 | 0 | 58,030 |
| quality defects | 122,918 | 368 | 0 | 122,550 |
| sales orders | 7,125 | 21 | 7 | 7,097 |
| public dataset (AI4I) | 10,000 | 0 | 0 | 10,000 |

## Repository layout

| Folder | Content |
|---|---|
| `docs/` | requirements, data model, data dictionary, ETL rules, public data description |
| `sql/` | database, schema, dimensions, facts, staging, ETL control tables and load procedures (run in numeric order) |
| `sql/tests/` | manual test scripts with the expected result written next to every check |
| `scripts/` | helper scripts (date dimension generator, public dataset download) |
| `data_generator/` | synthetic plant data generator and its validation script |
| `ssis/` | SSIS project: staging packages and the master package |
| `ssas/`, `powerbi/` | Tabular model, report (planned) |
| `python_alerts/`, `knime/` | anomaly detection, data-quality workflow (planned) |
| `data/` | reference data (committed); raw and public data (generated or downloaded, not committed) |

## How to build it

Requirements: SQL Server 2022 Developer, SQL Server Management Studio, Visual Studio with the SQL Server Integration Services extension, Python 3.10 or newer.

1. Generate the plant data, download the public dataset, and check the plant data:
   ```bash
   python -m venv .venv
   pip install -r requirements.txt
   python data_generator/generate_plant_data.py --out data
   python data_generator/validate_generated_data.py --data data
   python scripts/download_ai4i.py
   ```
2. In SSMS, run the scripts in `sql/` in this order:
   `00_create_database.sql`, `01_create_dimensions.sql`, `02_create_facts.sql`, `03_load_dim_date.sql`, `04_create_staging.sql`, `07_create_etl_control.sql`, `08_create_dimension_procs.sql`, `09_create_fact_production_proc.sql`, `10_create_fact_downtime_defect_procs.sql`, `11_create_fact_sales_proc.sql`, `12_create_master_proc.sql`, `13_create_ai4i_objects.sql`, `14_create_ai4i_proc.sql`.
   (`05_load_staging_manual.sql` and `06_profile_raw_production.sql` are optional helpers for exploring the raw files without SSIS.)
3. Open `ssis/ManufacturingETL` in Visual Studio, set the project parameter `DataDir` to the absolute path of the repository's `data` folder (with a trailing backslash), and run `Master_ETL.dtsx`.
4. Check the result:
   ```sql
   SELECT * FROM etl.vw_batch_summary WHERE etl_batch_id = (SELECT MAX(etl_batch_id) FROM etl.etl_batch);
   ```

All SQL scripts can be run more than once without creating duplicates.

## Roadmap

- [x] v0.1 Business requirements
- [x] v0.2 Data warehouse: schemas, dimensions, facts, date dimension with Jalali calendar
- [x] v0.3 Synthetic data generator and public dataset
- [x] v0.4 SSIS ETL with data-quality log, reconciliation and incremental load
- [ ] v0.5 SSAS Tabular model and DAX measures
- [ ] v0.6 Power BI dashboard with Row-Level Security
- [ ] v1.0 Python alerts, KNIME workflow, screenshots, demo video

## Key insights

To be written when the analysis is complete.

## Author

Amirhosein Zahedi · Data Analyst · [GitHub](https://github.com/amirhoseinzahedi)
