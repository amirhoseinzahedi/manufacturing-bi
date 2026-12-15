#!/usr/bin/env python3
"""
Validate the generated data against its ground truth.

Checks
  A. every injected issue is really present in the raw files (counts match the issue log)
  B. the hidden business events can be rediscovered from the raw data
  C. the generated production days respect the plant calendar (no Fridays)

Usage:
    python data_generator/validate_generated_data.py [--data data]
Exit code 0 = all checks passed, 1 = at least one failed.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

import pandas as pd

results: list[tuple[bool, str]] = []


def check(ok: bool, text: str) -> None:
    results.append((bool(ok), text))
    print(("PASS  " if ok else "FAIL  ") + text)


def canonical_machine(s: pd.Series) -> pd.Series:
    s = s.str.strip().str.upper().str.replace("-", "", regex=False)
    return s.str.replace(r"^M(\d)$", r"M0\1", regex=True)


def canonical_shift(s: pd.Series) -> pd.Series:
    return s.str.upper().str.replace(" ", "", regex=False)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="data")
    d = Path(ap.parse_args().data)

    gt = d / "_ground_truth"
    summary = json.loads((gt / "generation_summary.json").read_text(encoding="utf-8"))
    issues = pd.read_csv(gt / "injected_issues.csv")
    truth = pd.read_csv(gt / "truth_daily_line_kpi.csv", parse_dates=["prod_date"])
    prod = pd.read_csv(d / "raw" / "raw_production.csv", parse_dates=["prod_date"])
    ev = pd.read_csv(d / "raw" / "raw_downtime_events.csv", parse_dates=["prod_date"])
    de = pd.read_csv(d / "raw" / "raw_quality_defects.csv", parse_dates=["prod_date"])
    sales = pd.read_csv(d / "raw" / "raw_sales_orders.csv", parse_dates=["promised_date", "delivery_date"])
    products = pd.read_csv(d / "reference" / "ref_products.csv")

    n_issue = lambda f, k: int(((issues.file == f) & (issues.issue_type == k)).sum())  # noqa: E731

    print("\n== A. Injected data-quality problems are present ==")
    files = {"raw_production": (prod, "record_id", "production"),
             "raw_downtime_events": (ev, "event_id", "downtime_events"),
             "raw_quality_defects": (de, "defect_id", "quality_defects"),
             "raw_sales_orders": (sales, "order_id", "sales_orders")}
    for name, (df, key, clean_key) in files.items():
        uniq = df[key].nunique()
        dups = len(df) - uniq
        check(uniq == summary["clean_row_counts"][clean_key],
              f"{name}: {uniq} distinct ids = {summary['clean_row_counts'][clean_key]} clean rows")
        check(dups == n_issue(name, "duplicate_row"),
              f"{name}: {dups} duplicate rows = {n_issue(name, 'duplicate_row')} logged")

    p = prod.drop_duplicates("record_id")
    e = ev.drop_duplicates("event_id")
    x = de.drop_duplicates("defect_id")
    s = sales.drop_duplicates("order_id")

    pat = re.compile(r"^M\d\d$")
    for name, df in (("raw_production", p), ("raw_downtime_events", e), ("raw_quality_defects", x)):
        bad = int((~df.machine_code.astype(str).str.match(pat)).sum())
        check(bad == n_issue(name, "inconsistent_machine_code"),
              f"{name}: {bad} non-canonical machine codes = {n_issue(name, 'inconsistent_machine_code')} logged")

    bad_shift = int((~p.shift_code.isin(["S1", "S2", "S3"])).sum())
    check(bad_shift == n_issue("raw_production", "malformed_shift_code"),
          f"raw_production: {bad_shift} malformed shift codes = {n_issue('raw_production', 'malformed_shift_code')} logged")
    check(int(p.product_code.isna().sum()) == n_issue("raw_production", "missing_product_code"),
          "raw_production: missing product codes match the log")
    check(int((p.total_count < 0).sum()) == n_issue("raw_production", "negative_quantity"),
          "raw_production: negative quantities match the log")
    check(int((p.run_minutes > p.planned_minutes).sum()) == n_issue("raw_production", "run_exceeds_planned"),
          "raw_production: run time above planned time matches the log")
    check(int((p.ideal_cycle_sec == 0).sum()) == n_issue("raw_production", "zero_cycle_time"),
          "raw_production: zero cycle times match the log")
    check(int(e.reason_code.isna().sum()) == n_issue("raw_downtime_events", "missing_reason_code"),
          "raw_downtime_events: missing reason codes match the log")
    check(int(s.customer_code.isna().sum()) == n_issue("raw_sales_orders", "missing_customer_code"),
          "raw_sales_orders: missing customer codes match the log")
    check(int((s.qty_delivered < 0).sum()) == n_issue("raw_sales_orders", "negative_quantity"),
          "raw_sales_orders: negative delivered quantities match the log")
    for name, df in (("raw_production", p), ("raw_downtime_events", e), ("raw_quality_defects", x)):
        late = int(((df.source_load_date.astype("datetime64[ns]") - df.prod_date).dt.days > 1).sum())
        check(late == n_issue(name, "late_arriving"),
              f"{name}: {late} late-arriving rows = {n_issue(name, 'late_arriving')} logged")

    print("\n== B. Hidden business events can be rediscovered ==")
    e = e.copy()
    e["machine_code"] = canonical_machine(e.machine_code.astype(str))
    q = e.groupby([e.machine_code, e.prod_date.dt.to_period("Q")]).duration_min.sum().unstack(0)
    r07 = q.loc["2026Q3", "M07"] / q.loc["2025Q1", "M07"]
    r08 = q.loc["2026Q3", "M08"] / q.loc["2025Q1", "M08"]
    check(r07 >= 2.0 and r08 < 1.4,
          f"H1 wear-out: M07 downtime grew x{r07:.2f} (2025Q1 to 2026Q3) vs x{r08:.2f} for M08")

    t = truth.copy()
    t["rate"] = t.scrap / t.total
    l2 = t[t.line_code == "L2"].set_index("prod_date").rate
    window = l2["2026-03-09":"2026-03-15"]
    rest = l2.drop(window.index)
    check(window.mean() >= 2.5 * rest.mean(),
          f"H2 scrap spike: line 2 scrap rate {window.mean():.3f} in the event week vs {rest.mean():.3f} otherwise")

    d_ = s[s.order_status == "Delivered"].copy()
    d_["ontime"] = d_.delivery_date <= d_.promised_date
    d_["line"] = d_.product_code.map(dict(zip(products.product_code, products.line_code)))
    in_ev = (d_.line == "L2") & (d_.promised_date >= "2026-03-16") & (d_.promised_date <= "2026-04-12")
    check(d_[in_ev].ontime.mean() < 0.4 and d_[~in_ev].ontime.mean() > 0.85,
          f"H3 late deliveries: line 2 on-time {d_[in_ev].ontime.mean():.2f} in the window vs {d_[~in_ev].ontime.mean():.2f} otherwise")

    v = p[(p.total_count > 0) & (p.ideal_cycle_sec > 0) & (p.run_minutes > 0) & (p.run_minutes <= p.planned_minutes)].copy()
    v["shift_code"] = canonical_shift(v.shift_code)
    v["machine_code"] = canonical_machine(v.machine_code.astype(str))
    v["perf"] = v.total_count * v.ideal_cycle_sec / 60 / v.run_minutes
    l4 = v[v.machine_code.isin(["M10", "M11", "M12"])].groupby("shift_code").perf.mean()
    check(l4["S3"] <= min(l4["S1"], l4["S2"]) - 0.04,
          f"H4 weak night shift: line 4 performance S3 {l4['S3']:.3f} vs S1 {l4['S1']:.3f} / S2 {l4['S2']:.3f}")

    print("\n== C. Plant calendar ==")
    check(int((p.prod_date.dt.weekday == 4).sum()) == 0, "no production rows on Fridays")
    check(p.prod_date.nunique() == summary["operating_days"],
          f"{p.prod_date.nunique()} distinct production days = {summary['operating_days']} operating days")

    failed = [t_ for ok, t_ in results if not ok]
    print(f"\n{len(results) - len(failed)} of {len(results)} checks passed.")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
