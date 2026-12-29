# Public dataset: AI4I 2020 Predictive Maintenance

## Source and license
| | |
|---|---|
| Dataset | AI4I 2020 Predictive Maintenance Dataset |
| Repository | UCI Machine Learning Repository, dataset 601: https://archive.ics.uci.edu/dataset/601/predictive+maintenance |
| DOI | 10.24432/C5HS5C |
| Author | S. Matzka (2020), published in the International Conference on Artificial Intelligence for Industries |
| License | Creative Commons Attribution 4.0 International (CC BY 4.0). Attribution is required, so this page and the README name the source. |
| Size | 10,000 rows, 14 columns, no missing values (according to UCI) |

## What the data is, honestly
UCI describes it as **a synthetic dataset that reflects real predictive-maintenance data encountered in industry.** It is therefore a public, widely known benchmark with a realistic structure, **not** measurements from a real plant. This project says so in the README and never mixes it with the plant tables.

## Columns
| Column | Meaning |
|---|---|
| `UDI` | Row identifier (1 to 10,000) |
| `Product ID` | Product identifier. Its first letter equals `Type`. |
| `Type` | Product quality variant: L (low), M (medium), H (high) |
| `Air temperature [K]`, `Process temperature [K]` | Temperatures in kelvin |
| `Rotational speed [rpm]` | Rotation speed |
| `Torque [Nm]` | Torque |
| `Tool wear [min]` | Minutes of tool use |
| `Machine failure` | 1 if the machine failed in this reading (target) |
| `TWF`, `HDF`, `PWF`, `OSF`, `RNF` | Failure modes: tool wear, heat dissipation, power, overstrain, random failure |

## Download
```bash
python scripts/download_ai4i.py
```
The file is saved as `data/real/ai4i2020.csv` and is **not** committed (see `.gitignore`). The script validates the schema and the row count and prints a short profile and the SHA-256 of the file. If the network blocks the download, download the ZIP from the page above, put `ai4i2020.csv` into `data/real/`, and run `python scripts/download_ai4i.py --check-only`.

## How it is used in this project
| Use | Where |
|---|---|
| Failure-mode analysis: which mode causes most failures, relation to tool wear, torque and speed | Python analysis and one Power BI page |
| Failure and anomaly detection model (Isolation Forest and a supervised baseline) | `python_alerts/` |
| Storage | Separate tables `dwh.fact_machine_reading` and `dwh.dim_product_type` (see `data_model.md`, section 5), not related to the plant tables |

## Data-quality notes (completed after the first load)
- Failures are rare (about 3% of rows), so accuracy alone is a misleading metric; use precision, recall and PR-AUC.
- The label `Machine failure` and the five failure modes should be checked for consistency. The profile printed by the download script shows how many rows disagree.
- After the load, the warehouse reports the same numbers as the download script: 339 readings with `Machine failure = 1`, 348 readings with at least one failure mode, and 27 readings where the two disagree (rule A03). They are loaded unchanged. Any analysis must state which definition of "failure" it uses.

## Profile of the downloaded file
| | |
|---|---|
| SHA-256 | `dc6630cd9b1f0f853922fad78a1b6436570d3f1ec863f1dd5c4340ac56bc8a8e` |
| Rows / columns | 10,000 / 14 |
| Empty cells | 0 |
| `Machine failure = 1` | 339 rows (3.39%) |
| Rows with at least one failure mode | 348 |
| Rows where the label and the failure modes disagree | 27 |
| Product types | L 6,000, M 2,997, H 1,003 |