# Manufacturing Performance BI

End-to-end business intelligence platform for a **fictional manufacturing plant**: source files, SSIS ETL, a SQL Server data warehouse (star schema), an SSAS Tabular model and a Power BI dashboard, plus Python anomaly alerts.

**Status:** in progress. The data warehouse schema is done (milestone `v0.2-dwh`); ETL, semantic model and dashboard are next. See the [roadmap](#roadmap).

## The business problem

A plant runs 4 production lines with 12 machines over 3 shifts. Production, downtime, quality and sales data live in separate files. Reports are built by hand in Excel, the same KPI has different values in different departments, and nobody can explain why OEE dropped on one line or why deliveries became late.

This project integrates the data, standardizes the KPIs and delivers dashboards each audience can trust. Requirements, personas and acceptance criteria: [docs/requirements.md](docs/requirements.md).

## Architecture

```
Source files (MES/ERP-like CSV)
    -> SSIS ETL -> Staging (stg) -> Data Warehouse (dwh, star schema)
    -> SSAS Tabular model -> Power BI (multi-page report, Row-Level Security)

Python: data generation and daily KPI anomaly detection -> alert table in the warehouse
Data-quality log (etl schema): every rejected or corrected row is recorded
```

## Data model

Kimball star schema: 4 fact tables (production, downtime, defects, sales) and 8 conformed dimensions, with surrogate keys, an "Unknown" member in every dimension and a Jalali (Persian) calendar in the date dimension.

![Star schema](docs/data_model.png)

Details, grain of every table and design decisions: [docs/data_model.md](docs/data_model.md).

## Data

| Part | Source | Why |
|---|---|---|
| Plant operations (production, downtime, quality, sales) | **Synthetic**, generated with a fixed seed | No public dataset has this full structure. Known data-quality problems can be injected on purpose to prove the pipeline finds them. |
| Machine-failure analysis | **Public dataset**: AI4I 2020 Predictive Maintenance (UCI, CC BY 4.0) | An independent, widely known source. UCI describes it as synthetic data modelled on real predictive-maintenance data. |

All plant data is fictional and unrelated to any real company. The public dataset is kept in a separate part of the warehouse and is never presented as plant data. See [docs/public_data.md](docs/public_data.md).

## Repository layout

| Folder | Content |
|---|---|
| `docs/` | requirements, data model, public dataset notes |
| `sql/` | database, schema, dimension, fact and date-dimension scripts (run in numeric order) |
| `scripts/` | helper scripts (date dimension generator) |
| `data_generator/` | synthetic plant data generator |
| `ssis/`, `ssas/`, `powerbi/` | ETL packages, Tabular model, report (planned) |
| `python_alerts/`, `knime/` | anomaly detection, data-quality workflow (planned) |
| `data/` | raw, reference and public data (generated or downloaded, not committed) |

## How to build what exists so far

Requirements: SQL Server 2022 Developer, SQL Server Management Studio, Python 3.10 or newer.

1. Run the scripts in `sql/` in SSMS, in this order:
   `00_create_database.sql`, `01_create_dimensions.sql`, `02_create_facts.sql`, `03_load_dim_date.sql`
2. Optional: regenerate the date dimension script. The output must not change.
   ```bash
   python -m venv .venv
   pip install -r requirements.txt
   python scripts/generate_dim_date.py
   ```
3. Generate the synthetic plant data and validate it:
   ```bash
   python data_generator/generate_plant_data.py --out data
   python data_generator/validate_generated_data.py --data data
   ```
4. Download the public dataset:
   ```bash
   python scripts/download_ai4i.py
   ```

All scripts can be run more than once without creating duplicates.

## Roadmap

- [x] v0.1 Business requirements
- [x] v0.2 Data warehouse: schemas, dimensions, facts, date dimension with Jalali calendar
- [x] v0.3 Synthetic data generator and public dataset
- [ ] v0.4 SSIS ETL with data-quality log and incremental load
- [ ] v0.5 SSAS Tabular model and DAX measures
- [ ] v0.6 Power BI dashboard with Row-Level Security
- [ ] v1.0 Python alerts, KNIME workflow, screenshots, demo video

## Key insights

To be written when the analysis is complete.

## Author

Amirhosein Zahedi · Data Analyst · [GitHub](https://github.com/amirhoseinzahedi)

