#!/usr/bin/env python3
"""
Configures the Tabular model after the tables were imported with the Visual Studio wizard.

It edits ssas/ManufacturingTabular/Model.bim (a JSON file) and sets, in one repeatable step:
  - friendly table and column names ("Production", "Run Minutes", ...)
  - the relationships of the star schema (the ones the import wizard created are replaced)
  - hidden technical columns (keys, source ids, lineage)
  - no automatic summarization (numbers are added up by explicit measures, written in the next step)
  - sort-by columns (months, weekdays, shifts), number formats, two date hierarchies
  - the date table (marked as such; its "Unknown" row, key -1, is filtered out so the calendar is continuous)
  - descriptions of tables and columns, taken from docs/data_dictionary.md
It is safe to run again. A backup of the file is written next to it (Model.bim.bak, not committed).

Usage, from the repository root, with Visual Studio CLOSED (or the model designer closed):
    python scripts/configure_tabular_model.py
    python scripts/configure_tabular_model.py --model ssas/ManufacturingTabular/Model.bim --check
"""
import argparse
import json
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

# warehouse table -> name in the model
TABLES = {
    "dim_date": "Date", "dim_line": "Line", "dim_machine": "Machine", "dim_shift": "Shift",
    "dim_product": "Product", "dim_customer": "Customer", "dim_stop_reason": "Stop Reason",
    "dim_defect_type": "Defect Type", "dim_product_type": "Product Type",
    "fact_production": "Production", "fact_downtime": "Downtime", "fact_defect": "Defect",
    "fact_sales": "Sales", "fact_machine_reading": "Machine Reading",
}

# (fact table, fact column, dimension table, active?)  dimension key column = same name, except the dates
REL = []
for _f, _dims in {
    "fact_production": ["line_key", "machine_key", "shift_key", "product_key"],
    "fact_downtime": ["line_key", "machine_key", "shift_key", "stop_reason_key"],
    "fact_defect": ["line_key", "machine_key", "shift_key", "product_key", "defect_type_key"],
    "fact_sales": ["line_key", "customer_key", "product_key"],
}.items():
    REL.append((_f, "date_key" if _f != "fact_sales" else "order_date_key", "dim_date", "date_key", True))
    for _c in _dims:
        REL.append((_f, _c, "dim_" + _c[:-4], _c, True))
REL.append(("fact_sales", "promised_date_key", "dim_date", "date_key", False))
REL.append(("fact_sales", "delivery_date_key", "dim_date", "date_key", False))
REL.append(("fact_machine_reading", "product_type_key", "dim_product_type", "product_type_key", True))

SORT_BY = {("dim_date", "month_name"): "month_number", ("dim_date", "day_name"): "day_of_week_number",
           ("dim_date", "jalali_month_name"): "jalali_month_number", ("dim_shift", "shift_name"): "shift_key"}

WORDS = {"id": "ID", "iso": "ISO", "rpm": "RPM", "twf": "TWF", "hdf": "HDF", "pwf": "PWF", "osf": "OSF",
         "rnf": "RNF", "udi": "UDI", "nm": "Nm", "k": "K", "min": "Min", "sec": "Sec", "qty": "Qty"}

FORMAT_ONE_DECIMAL = {"air_temperature_k", "process_temperature_k", "torque_nm"}
HIDE_EXACT = {"etl_batch_id", "source_load_date", "valid_from", "valid_to"}

HIERARCHIES = {"dim_date": [("Calendar", ["year", "quarter", "month_name", "full_date"]),
                            ("Jalali Calendar", ["jalali_year", "jalali_month_name", "jalali_day"])]}


def friendly(col):
    return " ".join(WORDS.get(w, w.capitalize()) for w in col.split("_"))


def source_table(table):
    """Which warehouse table does this model table come from? Looks at the partition source."""
    text = json.dumps([p.get("source", {}) for p in table.get("partitions", [])])
    m = re.search(r'Item=\\*"((?:dim|fact)_[a-z_]+)', text) or re.search(r"\b((?:dim|fact)_[a-z_]+)", text)
    if m and m.group(1) in TABLES:
        return m.group(1)
    for wh, nice in TABLES.items():
        if table["name"] in (wh, nice):
            return wh
    return None


def read_dictionary(path):
    """docs/data_dictionary.md -> {warehouse table: (description, {column: description})}"""
    out, cur = {}, None
    if not path.exists():
        return out
    for line in path.read_text(encoding="utf-8").splitlines():
        h = re.match(r"### `(?:dwh|etl)\.(\w+)`", line)
        if h:
            cur = h.group(1)
            out[cur] = ["", {}]
            continue
        if line.startswith("## "):
            cur = None
        if not cur:
            continue
        r = re.match(r"\| `(\w+)` \|[^|]*\|[^|]*\|[^|]*\| (.*) \|$", line)
        if r:
            out[cur][1][r.group(1)] = re.sub(r"[`*]", "", r.group(2))
        elif line.strip() and not line.startswith("|") and not out[cur][0]:
            out[cur][0] = re.sub(r"[`*]", "", line.strip())
    return {k: (v[0], v[1]) for k, v in out.items()}



def exclude_unknown_date(table):
    """The date table must be a continuous calendar, so the Unknown row (date_key = -1) is not loaded.
    Facts that point to it (a delivery date of an undelivered order) show up under (Blank), which is correct."""
    for p in table.get("partitions", []):
        src = p.get("source", {})
        if src.get("type") == "m":
            expr = src["expression"]
            lines = expr.split("\n") if isinstance(expr, str) else list(expr)
            if any("[date_key] <> -1" in l for l in lines):
                return True
            idx = [i for i, l in enumerate(lines) if l.strip() == "in"]
            if not idx or idx[-1] + 1 >= len(lines):
                return False
            i = idx[-1]
            var = lines[i + 1].strip()
            prev = max(j for j in range(i) if lines[j].strip())
            if not lines[prev].rstrip().endswith(","):
                lines[prev] = lines[prev].rstrip() + ","
            lines.insert(i, f'    #"Known dates" = Table.SelectRows({var}, each [date_key] <> -1)')
            lines[i + 2] = '    #"Known dates"'      # "in" is now at i + 1
            src["expression"] = lines
            return True
        if src.get("type") == "query":
            q = src.get("query", "")
            if "date_key] <> -1" in q or "date_key <> -1" in q:
                return True
            src["query"] = q.rstrip().rstrip(";") + (" AND " if re.search(r"\bWHERE\b", q, re.I) else " WHERE ") + "date_key <> -1"
            return True
    return False

def configure(model, dictionary):
    report = []
    tables = {}
    for t in model["tables"]:
        wh = source_table(t)
        if wh:
            tables[wh] = t
        else:
            report.append(f"  ignored table (not a warehouse table of the star): {t['name']}")
    missing = sorted(set(TABLES) - set(tables))
    if missing:
        sys.exit("These warehouse tables are not in the model yet: " + ", ".join(missing) +
                 "\nImport them with the wizard first (Model > Import from Data Source).")

    # 1) names: column names first (the original name is the key everywhere below)
    colmap = {}                                   # (wh table, original column) -> final name
    for wh, t in tables.items():
        for c in t["columns"]:
            if c.get("type") == "rowNumber":
                continue
            orig = c.get("sourceColumn") or c["name"]
            new = friendly(orig)
            colmap[(wh, orig)] = new
            c["_orig"] = orig
            c["name"] = new
    for wh, t in tables.items():
        t["name"] = TABLES[wh]

    def col(wh, orig):
        for c in tables[wh]["columns"]:
            if c.get("_orig") == orig:
                return c
        sys.exit(f"Column {orig} not found in {wh}")

    # 2) relationships: drop what the wizard created, create the intended ones
    model["relationships"] = []
    for f, fc, d, dc, active in REL:
        rel = {"name": f"{TABLES[f]}_{colmap[(f, fc)]}_{TABLES[d]}".replace(" ", ""),
               "fromTable": TABLES[f], "fromColumn": colmap[(f, fc)],
               "toTable": TABLES[d], "toColumn": colmap[(d, dc)]}
        if not active:
            rel["isActive"] = False
        model["relationships"].append(rel)
    report.append(f"  relationships: {len(model['relationships'])} "
                  f"({sum(1 for r in model['relationships'] if r.get('isActive', True))} active, "
                  f"{sum(1 for r in model['relationships'] if not r.get('isActive', True))} inactive)")

    # 3) columns: hidden, summarization, sort, format, description
    hidden = 0
    for wh, t in tables.items():
        tdesc, cdesc = dictionary.get(wh, ("", {}))
        if tdesc:
            t["description"] = tdesc
        for c in t["columns"]:
            o = c.get("_orig")
            if o is None:
                continue
            c["summarizeBy"] = "none"
            if o.endswith("_key") or o.startswith("source_") or o in HIDE_EXACT:
                c["isHidden"] = True
                hidden += 1
            elif "isHidden" in c:
                del c["isHidden"]
            if (wh, o) in SORT_BY:
                c["sortByColumn"] = col(wh, SORT_BY[(wh, o)])["name"]
            dt = c.get("dataType")
            if o in FORMAT_ONE_DECIMAL:
                c["formatString"] = "0.0"
            elif dt == "decimal":
                c["formatString"] = "#,0.00"
            elif dt == "int64" and wh.startswith("fact_"):
                c["formatString"] = "#,0"
            elif dt == "dateTime" and o in ("full_date", "stop_start", "stop_end"):
                c["formatString"] = "yyyy-mm-dd" if o == "full_date" else "yyyy-mm-dd hh:nn:ss"
            if o in cdesc:
                c["description"] = cdesc[o]

    # 4) date table
    d = tables["dim_date"]
    if exclude_unknown_date(d):
        report.append("  date table: Unknown row (key -1) excluded")
    else:
        report.append("  WARNING: could not edit the Date partition. In the designer, filter the Date table: date_key <> -1")
    d["dataCategory"] = "Time"
    col("dim_date", "full_date")["isKey"] = True

    # 5) hierarchies of the date table
    d["hierarchies"] = [{"name": name,
                         "levels": [{"name": col("dim_date", o)["name"], "ordinal": i, "column": col("dim_date", o)["name"]}
                                    for i, o in enumerate(cols)]}
                        for name, cols in HIERARCHIES["dim_date"]]

    # 6) model level: required later by calculation groups, and keeps users from adding up columns by accident
    model["discourageImplicitMeasures"] = True

    for t in tables.values():
        for c in t["columns"]:
            c.pop("_orig", None)
    report.append(f"  hidden technical columns: {hidden}")
    report.append(f"  tables configured: {len(tables)}")
    return report


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default=None, help="path of Model.bim (default: the first .bim under ssas/)")
    ap.add_argument("--check", action="store_true", help="only report, do not write")
    a = ap.parse_args()
    path = Path(a.model) if a.model else next(iter(sorted((ROOT / "ssas").rglob("*.bim"))), None)
    if not path or not path.exists():
        sys.exit("Model.bim not found. Pass --model <path>.")
    raw = path.read_bytes()
    bom = raw.startswith(b"\xef\xbb\xbf")
    doc = json.loads(raw.decode("utf-8-sig"))
    model = doc["model"] if "model" in doc else doc.get("create", {}).get("database", {}).get("model")
    if model is None:
        sys.exit("This file has no 'model' section. Is it a Model.bim?")
    report = configure(model, read_dictionary(ROOT / "docs" / "data_dictionary.md"))
    print(f"Model: {path}")
    print("\n".join(report))
    if a.check:
        print("(check only, nothing written)")
        return
    shutil.copyfile(path, str(path) + ".bak")
    text = json.dumps(doc, indent=2, ensure_ascii=False)
    path.write_bytes((b"\xef\xbb\xbf" if bom else b"") + text.encode("utf-8"))
    print("Written. Backup: " + str(path) + ".bak")


if __name__ == "__main__":
    main()
