#!/usr/bin/env python3
"""
Synthetic plant data generator for the Manufacturing Performance BI project.

Creates a fictional plant (4 lines, 12 machines, 3 shifts, 24 months) and writes:
  <out>/reference/      clean master data (committed to the repo)
  <out>/raw/            MES/ERP-like source files WITH injected data-quality problems
  <out>/_ground_truth/  every injected issue, the hidden business events, clean daily KPIs

Everything is driven by one seed, so the output is fully reproducible.
All data is fictional and unrelated to any real company.

Calendar: the plant does not operate on Fridays or on the fixed Iranian holidays used by
dwh.dim_date (is_holiday), so the generated data and the date dimension agree.

Usage:
    python data_generator/generate_plant_data.py --out data [--seed 42]
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

# reuse the calendar logic of the date dimension (single source of truth for holidays)
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from generate_dim_date import FIXED_HOLIDAYS, gregorian_to_jalali  # noqa: E402, RUF100

# ----------------------------------------------------------------------------
# Plant constants
# ----------------------------------------------------------------------------
START = pd.Timestamp("2024-12-01")
END = pd.Timestamp("2026-11-30")
SHIFTS = ["S1", "S2", "S3"]
SHIFT_START_HOUR = {"S1": 6, "S2": 14, "S3": 22}
SHIFT_MIN = 480  # shift length in minutes
PLANNED_MIN = 450  # planned production time (shift minus 30 min break)

# Hidden business events (the analysis should rediscover these)
WEAR_MACHINE = "M07"
WEAR_START = pd.Timestamp("2025-09-01")  # progressive wear-out
SCRAP_EVENT = (
    "L2",
    pd.Timestamp("2026-03-09"),
    pd.Timestamp("2026-03-15"),
)  # supplier change
LATE_DELIVERY = (
    "L2",
    pd.Timestamp("2026-03-16"),
    pd.Timestamp("2026-04-12"),
)  # consequence of the scrap week
NIGHT_PENALTY = ("L4", "S3", 0.06)  # weak night shift on line 4


# ----------------------------------------------------------------------------
# Reference (master) data
# ----------------------------------------------------------------------------
def build_reference(rng: np.random.Generator) -> dict[str, pd.DataFrame]:
    lines = pd.DataFrame(
        {
            "line_code": ["L1", "L2", "L3", "L4"],
            "line_name": ["Stamping", "Molding", "Welding", "Assembly and Packing"],
        }
    )

    machines = pd.DataFrame({"machine_code": [f"M{i:02d}" for i in range(1, 13)]})
    machines["line_code"] = [f"L{(i - 1) // 3 + 1}" for i in range(1, 13)]
    machines = machines.merge(lines, on="line_code")
    machines["machine_name"] = [
        f"{ln} - Machine {(i % 3) + 1}" for i, ln in enumerate(machines["line_name"])
    ]
    machines["install_year"] = rng.integers(2012, 2023, len(machines))
    machines = machines[["machine_code", "machine_name", "line_code", "install_year"]]

    products = pd.DataFrame(
        {
            "product_code": [f"P{i:02d}" for i in range(1, 9)],
            "product_name": [
                "Bracket S",
                "Bracket L",
                "Housing A",
                "Housing B",
                "Frame X",
                "Frame Y",
                "Panel M",
                "Panel L",
            ],
            "line_code": ["L1", "L1", "L2", "L2", "L3", "L3", "L4", "L4"],
            "ideal_cycle_sec": [22, 28, 35, 40, 48, 55, 30, 38],
            "unit_price": [4.5, 6.0, 9.5, 11.0, 14.0, 16.5, 8.0, 10.5],
        }
    )
    products["unit_cost"] = (
        products["unit_price"] * rng.uniform(0.55, 0.70, len(products))
    ).round(2)

    regions = ["Tehran", "Alborz", "Isfahan", "Khorasan", "Fars", "Tabriz"]
    customers = pd.DataFrame(
        {
            "customer_code": [f"C{i:02d}" for i in range(1, 16)],
            "customer_name": [f"Customer {i:02d}" for i in range(1, 16)],
            "region": [regions[i % len(regions)] for i in range(15)],
        }
    )

    # reason_code, name, category, is_failure, (generator only) weight and mean duration in minutes
    stop_reasons = pd.DataFrame(
        [
            ("R01", "Changeover", "Planned", 0, 0.14, 25),
            ("R02", "Planned maintenance", "Planned", 0, 0.05, 40),
            ("R03", "Mechanical failure", "Unplanned", 1, 0.17, 32),
            ("R04", "Electrical failure", "Unplanned", 1, 0.10, 28),
            ("R05", "Material shortage", "Unplanned", 0, 0.12, 18),
            ("R06", "Jam / blockage", "Unplanned", 0, 0.14, 8),
            ("R07", "Tool change", "Planned", 0, 0.08, 15),
            ("R08", "Quality adjustment", "Unplanned", 0, 0.08, 14),
            ("R09", "Operator absence", "Unplanned", 0, 0.04, 20),
            ("R10", "Waiting for maintenance", "Unplanned", 0, 0.04, 22),
            ("R11", "Sensor / control fault", "Unplanned", 1, 0.04, 16),
        ],
        columns=[
            "reason_code",
            "reason_name",
            "category",
            "is_failure",
            "weight",
            "mean_min",
        ],
    )

    defect_types = pd.DataFrame(
        [
            ("D01", "Dimensional deviation", 0.24),
            ("D02", "Surface scratch", 0.20),
            ("D03", "Crack", 0.08),
            ("D04", "Weld defect", 0.10),
            ("D05", "Paint defect", 0.10),
            ("D06", "Contamination", 0.08),
            ("D07", "Assembly error", 0.12),
            ("D08", "Other", 0.08),
        ],
        columns=["defect_code", "defect_name", "weight"],
    )

    shifts = pd.DataFrame(
        {
            "shift_code": SHIFTS,
            "shift_name": ["Morning", "Evening", "Night"],
            "start_hour": [6, 14, 22],
            "end_hour": [14, 22, 6],
        }
    )
    return {
        "lines": lines,
        "machines": machines,
        "products": products,
        "customers": customers,
        "stop_reasons": stop_reasons,
        "defect_types": defect_types,
        "shifts": shifts,
    }


def operating_days() -> pd.DatetimeIndex:
    """Every day except Fridays and the fixed Iranian holidays (same rule as dim_date.is_holiday)."""
    keep = []
    for d in pd.date_range(START, END):
        if d.weekday() == 4:  # Friday
            continue
        _, jm, jd = gregorian_to_jalali(d.year, d.month, d.day)
        if (jm, jd) in FIXED_HOLIDAYS:
            continue
        keep.append(d)
    return pd.DatetimeIndex(keep)


# ----------------------------------------------------------------------------
# Production, downtime events and defects
# ----------------------------------------------------------------------------
def build_production(rng, ref, days):
    machines, products, reasons = ref["machines"], ref["products"], ref["stop_reasons"]
    mach_factor = dict(
        zip(machines.machine_code, rng.uniform(0.80, 1.25, len(machines)))
    )
    mach_perf_off = dict(
        zip(machines.machine_code, rng.normal(0, 0.012, len(machines)))
    )
    line_of = dict(zip(machines.machine_code, machines.line_code))
    line_products = products.groupby("line_code").product_code.apply(list).to_dict()
    cycle = dict(zip(products.product_code, products.ideal_cycle_sec))

    grid = pd.MultiIndex.from_product(
        [days, machines.machine_code, SHIFTS],
        names=["prod_date", "machine_code", "shift_code"],
    ).to_frame(index=False)
    n = len(grid)
    grid["line_code"] = grid.machine_code.map(line_of)
    pick = rng.integers(0, 2, n)
    grid["product_code"] = [line_products[l][p] for l, p in zip(grid.line_code, pick)]

    r_codes = reasons.reason_code.to_numpy()
    r_w = reasons.weight.to_numpy(dtype=float)
    r_mean = reasons.mean_min.to_numpy(dtype=float)
    mech = int(np.where(r_codes == "R03")[0][0])
    elec = int(np.where(r_codes == "R04")[0][0])
    wear_span = (END - WEAR_START).days

    downtime = np.zeros(n, dtype=int)
    wear_t = np.zeros(n)
    ev_rows = []
    for i, (d, m, s) in enumerate(
        zip(grid.prod_date, grid.machine_code, grid.shift_code)
    ):
        lam = 2.4 * mach_factor[m]
        w = r_w.copy()
        dur_mult = np.ones(len(r_w))
        if m == WEAR_MACHINE and d >= WEAR_START:
            t = min((d - WEAR_START).days / wear_span, 1.0)
            wear_t[i] = t
            lam *= 1 + 1.4 * t
            w[mech] *= 1 + 5 * t
            w[elec] *= 1 + 1 * t
            dur_mult[mech] = 1 + 0.6 * t
        k = rng.poisson(lam)
        if k == 0:
            continue
        idx = rng.choice(len(w), size=k, p=w / w.sum())
        mu = np.log(r_mean[idx] * dur_mult[idx]) - 0.18
        dur = np.clip(np.round(rng.lognormal(mu, 0.6)), 2, 120)
        if dur.sum() > 330:
            dur = np.maximum(np.round(dur * 330 / dur.sum()), 1)
        dur = dur.astype(int)
        free = SHIFT_MIN - dur.sum()
        gaps = rng.dirichlet(np.ones(k + 1)) * free
        base = d + pd.Timedelta(hours=SHIFT_START_HOUR[s])
        cursor = 0
        for j in range(k):
            cursor = max(cursor, int(round(gaps[: j + 1].sum() + dur[:j].sum())))  # noqa: RUF046
            st = base + pd.Timedelta(minutes=cursor)
            en = st + pd.Timedelta(minutes=int(dur[j]))
            ev_rows.append((d, s, m, st, en, int(dur[j]), r_codes[idx[j]]))
            cursor += int(dur[j])
        downtime[i] = dur.sum()

    events = pd.DataFrame(
        ev_rows,
        columns=[
            "prod_date",
            "shift_code",
            "machine_code",
            "stop_start",
            "stop_end",
            "duration_min",
            "reason_code",
        ],
    )
    events.insert(0, "event_id", np.arange(1, len(events) + 1))

    perf = rng.normal(0.905, 0.03, n) + grid.machine_code.map(mach_perf_off).to_numpy()
    night = (
        (grid.line_code == NIGHT_PENALTY[0]) & (grid.shift_code == NIGHT_PENALTY[1])
    ).to_numpy()
    perf = np.clip(np.where(night, perf - NIGHT_PENALTY[2], perf), 0.60, 0.99)

    run = PLANNED_MIN - downtime
    cyc = grid.product_code.map(cycle).to_numpy()
    total = np.floor(run * 60 / cyc * perf).astype(int)

    base_rate = grid.line_code.map(
        {"L1": 0.018, "L2": 0.022, "L3": 0.025, "L4": 0.015}
    ).to_numpy()
    rate = base_rate * rng.gamma(8, 1 / 8, n)
    in_scrap_event = (
        (grid.line_code == SCRAP_EVENT[0])
        & (grid.prod_date >= SCRAP_EVENT[1])
        & (grid.prod_date <= SCRAP_EVENT[2])
    ).to_numpy()
    rate = np.where(in_scrap_event, rate * 3.5, rate) * (1 + 0.4 * wear_t)
    scrap = rng.binomial(total, np.clip(rate, 0, 0.5))

    prod = grid.copy()
    prod.insert(0, "record_id", np.arange(1, n + 1))
    prod["planned_minutes"] = PLANNED_MIN
    prod["run_minutes"] = run
    prod["ideal_cycle_sec"] = cyc
    prod["total_count"] = total
    prod["good_count"] = total - scrap
    prod["scrap_count"] = scrap
    prod["_scrap_event"] = in_scrap_event
    return prod, events


def build_defects(rng, prod, ref):
    dt = ref["defect_types"]
    codes = dt.defect_code.to_numpy()
    w0 = dt.weight.to_numpy(dtype=float)
    contam = int(np.where(codes == "D06")[0][0])
    surface = int(np.where(codes == "D02")[0][0])
    rows = []
    for d, s, m, sc, ev in zip(
        prod.prod_date,
        prod.shift_code,
        prod.machine_code,
        prod.scrap_count,
        prod._scrap_event,
    ):
        if sc <= 0:
            continue
        w = w0.copy()
        if ev:
            w[contam] *= 6
            w[surface] *= 4
        cnt = rng.multinomial(int(sc), w / w.sum())
        for c, q in zip(codes, cnt):
            if q > 0:
                rows.append((d, s, m, c, int(q)))
    df = pd.DataFrame(
        rows,
        columns=[
            "prod_date",
            "shift_code",
            "machine_code",
            "defect_code",
            "defect_qty",
        ],
    )
    df.insert(0, "defect_id", np.arange(1, len(df) + 1))
    return df


# ----------------------------------------------------------------------------
# Sales and delivery
# ----------------------------------------------------------------------------
def build_sales(rng, ref, days):
    products, customers = ref["products"], ref["customers"]
    t = np.asarray((days - START).days) / (END - START).days
    season = 1 + 0.15 * np.sin(2 * np.pi * (days.dayofyear.to_numpy() - 60) / 365)
    counts = rng.poisson(11 * season * (1 + 0.12 * t))
    order_date = pd.DatetimeIndex(np.repeat(days.values, counts))
    n = len(order_date)

    cust_w = 1 / np.arange(1, 16) ** 0.6
    cust_w /= cust_w.sum()
    cust = rng.choice(customers.customer_code.to_numpy(), size=n, p=cust_w)
    prod_w = rng.dirichlet(np.full(8, 8.0))
    prod = rng.choice(products.product_code.to_numpy(), size=n, p=prod_w)
    qty = np.clip(
        np.round(rng.lognormal(np.log(1500), 0.55, n) / 50) * 50, 100, 12000
    ).astype(int)

    price_map = dict(zip(products.product_code, products.unit_price))
    line_map = dict(zip(products.product_code, products.line_code))
    cust_disc = dict(
        zip(customers.customer_code, rng.uniform(0.92, 1.0, len(customers)))
    )
    unit_price = np.round([price_map[p] * cust_disc[c] for p, c in zip(prod, cust)], 2)

    promised = order_date + pd.to_timedelta(rng.integers(5, 15, n), unit="D")
    in_event = (
        (np.array([line_map[p] for p in prod]) == LATE_DELIVERY[0])
        & (promised >= LATE_DELIVERY[1])
        & (promised <= LATE_DELIVERY[2])
    )
    late_p = np.where(in_event, 0.80, 0.07)
    is_late = rng.random(n) < late_p
    delay = np.where(
        is_late,
        rng.integers(1, 7, n) + in_event * rng.integers(0, 5, n),
        -rng.integers(0, 3, n),
    )
    delivery = promised + pd.to_timedelta(delay, unit="D")

    cancelled = rng.random(n) < 0.02
    still_open = (np.asarray(delivery > END)) & ~cancelled
    status = np.where(cancelled, "Cancelled", np.where(still_open, "Open", "Delivered"))
    delivered = status == "Delivered"

    full = rng.random(n) < np.where(in_event, 0.80, 0.96)
    partial = np.floor(qty * rng.uniform(0.60, 0.98, n) / 50) * 50
    qty_del = np.where(delivered, np.where(full, qty, partial), 0).astype(int)

    return pd.DataFrame(
        {
            "order_id": [f"SO{i:06d}" for i in range(1, n + 1)],
            "customer_code": cust,
            "product_code": prod,
            "order_date": order_date,
            "promised_date": promised,
            "delivery_date": pd.Series(delivery).where(delivered),
            "qty_ordered": qty,
            "qty_delivered": qty_del,
            "unit_price": unit_price,
            "order_status": status,
        }
    )


# ----------------------------------------------------------------------------
# Ground-truth KPIs (clean) for later validation
# ----------------------------------------------------------------------------
def daily_truth(prod):
    g = prod.groupby(["prod_date", "line_code"], as_index=False).agg(
        planned=("planned_minutes", "sum"),
        run=("run_minutes", "sum"),
        total=("total_count", "sum"),
        good=("good_count", "sum"),
        scrap=("scrap_count", "sum"),
    )
    ideal_min = (
        (prod.total_count * prod.ideal_cycle_sec / 60)
        .groupby([prod.prod_date, prod.line_code])
        .sum()
        .reset_index(name="ideal_min")
    )
    g = g.merge(ideal_min, on=["prod_date", "line_code"])
    g["availability"] = g.run / g.planned
    g["performance"] = (g.ideal_min / g.run).clip(upper=1.0)
    g["quality"] = g.good / g.total
    g["oee"] = g.availability * g.performance * g.quality
    return g.drop(columns="ideal_min")


# ----------------------------------------------------------------------------
# Data-quality problem injection
# ----------------------------------------------------------------------------
def _pick(rng, n, frac):
    return rng.choice(n, size=max(1, int(round(n * frac))), replace=False)  # noqa: RUF046


def _set(df, idx, col, values):
    df.iloc[idx, df.columns.get_loc(col)] = values


def inject_problems(rng, prod, events, defects, sales):
    issues: list[tuple[str, int | str, str]] = []

    def log(file, keys, kind):
        issues.extend((file, k, kind) for k in keys)

    prod, events, defects, sales = (x.copy() for x in (prod, events, defects, sales))
    prod = prod.drop(columns="_scrap_event")

    # normal load date: the day after production
    for df in (prod, events, defects):
        df["source_load_date"] = df["prod_date"] + pd.Timedelta(days=1)
    sales["last_updated_date"] = sales["delivery_date"].fillna(sales["order_date"])

    # 1) late-arriving records (a production row and its events/defects arrive 7 to 25 days late)
    idx = _pick(rng, len(prod), 0.01)
    late_keys = prod.iloc[idx][["prod_date", "machine_code", "shift_code"]].copy()
    late_keys["_late"] = pd.to_timedelta(rng.integers(7, 26, len(late_keys)), unit="D")
    for name, df, keycol in (
        ("raw_production", prod, "record_id"),
        ("raw_downtime_events", events, "event_id"),
        ("raw_quality_defects", defects, "defect_id"),
    ):
        m = df.merge(
            late_keys, on=["prod_date", "machine_code", "shift_code"], how="left"
        )
        late_mask = m["_late"].notna().to_numpy()
        delayed = (m["prod_date"] + m["_late"]).to_numpy()
        df["source_load_date"] = np.where(
            late_mask, delayed, df["source_load_date"].to_numpy()
        )
        log(name, df.loc[late_mask, keycol].tolist(), "late_arriving")

    # 2) inconsistent machine codes (every variant differs from the canonical code)
    def variants(codes):
        out = []
        for c in codes:
            num = int(c[1:])
            options = [f"M-{num:02d}", f"m{num:02d}", f" M{num:02d} "]
            if num < 10:
                options.append(f"M{num}")
            out.append(options[int(rng.integers(0, len(options)))])
        return out

    for name, df, key in (
        ("raw_production", prod, "record_id"),
        ("raw_downtime_events", events, "event_id"),
        ("raw_quality_defects", defects, "defect_id"),
    ):
        idx = _pick(rng, len(df), 0.02)
        _set(df, idx, "machine_code", variants(df.iloc[idx]["machine_code"]))
        log(name, df.iloc[idx][key].tolist(), "inconsistent_machine_code")

    # 3) production-specific problems
    idx = _pick(rng, len(prod), 0.003)
    _set(prod, idx, "product_code", None)
    log("raw_production", prod.iloc[idx]["record_id"].tolist(), "missing_product_code")

    idx = _pick(rng, len(prod), 0.001)
    _set(prod, idx, "total_count", -prod.iloc[idx]["total_count"].to_numpy())
    log("raw_production", prod.iloc[idx]["record_id"].tolist(), "negative_quantity")

    idx = _pick(
        rng, len(prod), 0.001
    )  # run time longer than planned time (always exceeds)
    _set(
        prod,
        idx,
        "run_minutes",
        prod.iloc[idx]["planned_minutes"].to_numpy() + rng.integers(10, 61, len(idx)),
    )
    log("raw_production", prod.iloc[idx]["record_id"].tolist(), "run_exceeds_planned")

    idx = _pick(rng, len(prod), 0.0005)
    _set(prod, idx, "ideal_cycle_sec", 0)
    log("raw_production", prod.iloc[idx]["record_id"].tolist(), "zero_cycle_time")

    idx = _pick(rng, len(prod), 0.003)
    bad_shift = [[" s1", "s2 ", "S 3"][int(rng.integers(0, 3))] for _ in idx]
    _set(prod, idx, "shift_code", bad_shift)
    log("raw_production", prod.iloc[idx]["record_id"].tolist(), "malformed_shift_code")

    # 4) downtime: missing reason
    idx = _pick(rng, len(events), 0.008)
    _set(events, idx, "reason_code", None)
    log(
        "raw_downtime_events",
        events.iloc[idx]["event_id"].tolist(),
        "missing_reason_code",
    )

    # 5) sales
    idx = _pick(rng, len(sales), 0.002)
    _set(sales, idx, "customer_code", None)
    log(
        "raw_sales_orders",
        sales.iloc[idx]["order_id"].tolist(),
        "missing_customer_code",
    )

    delivered_idx = np.where(sales.order_status.to_numpy() == "Delivered")[0]
    idx = rng.choice(delivered_idx, size=max(1, int(len(sales) * 0.001)), replace=False)
    _set(sales, idx, "qty_delivered", -sales.iloc[idx]["qty_delivered"].to_numpy())
    log("raw_sales_orders", sales.iloc[idx]["order_id"].tolist(), "negative_quantity")

    # 6) exact duplicate rows (inserted right after the original row)
    def add_dups(name, df, key, frac):
        df = df.reset_index(drop=True)
        df["_ord"] = np.arange(len(df))
        idx = _pick(rng, len(df), frac)
        dup = df.iloc[idx]
        log(name, dup[key].tolist(), "duplicate_row")
        out = (
            pd.concat([df, dup]).sort_values("_ord", kind="stable").drop(columns="_ord")
        )
        return out.reset_index(drop=True)

    prod = add_dups("raw_production", prod, "record_id", 0.005)
    events = add_dups("raw_downtime_events", events, "event_id", 0.005)
    defects = add_dups("raw_quality_defects", defects, "defect_id", 0.003)
    sales = add_dups("raw_sales_orders", sales, "order_id", 0.003)

    issues_df = pd.DataFrame(issues, columns=["file", "record_key", "issue_type"])
    return prod, events, defects, sales, issues_df


# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------
def generate(out: Path, seed: int) -> None:
    rng = np.random.default_rng(seed)
    ref = build_reference(rng)
    days = operating_days()
    prod, events = build_production(rng, ref, days)
    defects = build_defects(rng, prod, ref)
    sales = build_sales(rng, ref, days)
    truth = daily_truth(prod)

    clean_counts = {
        "production": len(prod),
        "downtime_events": len(events),
        "quality_defects": len(defects),
        "sales_orders": len(sales),
    }

    # event times as text so that all other date columns can share one date format
    for c in ("stop_start", "stop_end"):
        events[c] = events[c].dt.strftime("%Y-%m-%d %H:%M:%S")

    raw_prod, raw_ev, raw_def, raw_sales, issues = inject_problems(
        rng, prod, events, defects, sales
    )

    for sub in ("reference", "raw", "_ground_truth"):
        (out / sub).mkdir(parents=True, exist_ok=True)

    ref_files = {
        "lines": "ref_lines",
        "machines": "ref_machines",
        "products": "ref_products",
        "customers": "ref_customers",
        "stop_reasons": "ref_stop_reasons",
        "defect_types": "ref_defect_types",
        "shifts": "ref_shifts",
    }
    for key, fname in ref_files.items():
        df = ref[key].drop(
            columns=["weight", "mean_min"], errors="ignore"
        )  # generator internals
        df.to_csv(out / "reference" / f"{fname}.csv", index=False)

    kw = dict(index=False, date_format="%Y-%m-%d", lineterminator="\n")  # noqa: C408
    raw_prod.to_csv(out / "raw" / "raw_production.csv", **kw)
    raw_ev.to_csv(out / "raw" / "raw_downtime_events.csv", **kw)
    raw_def.to_csv(out / "raw" / "raw_quality_defects.csv", **kw)
    raw_sales.to_csv(out / "raw" / "raw_sales_orders.csv", **kw)

    gt = out / "_ground_truth"
    issues.to_csv(gt / "injected_issues.csv", index=False, lineterminator="\n")
    truth.to_csv(
        gt / "truth_daily_line_kpi.csv",
        index=False,
        date_format="%Y-%m-%d",
        lineterminator="\n",
    )

    hidden = [
        {
            "id": "H1",
            "type": "machine wear-out",
            "machine": WEAR_MACHINE,
            "from": str(WEAR_START.date()),
            "effect": "stop rate rises up to 2.4x, mechanical failures dominate, longer repairs, scrap up to +40%",
        },
        {
            "id": "H2",
            "type": "supplier change / scrap spike",
            "line": SCRAP_EVENT[0],
            "from": str(SCRAP_EVENT[1].date()),
            "to": str(SCRAP_EVENT[2].date()),
            "effect": "scrap x3.5, contamination and surface defects dominate",
        },
        {
            "id": "H3",
            "type": "late deliveries (consequence of H2)",
            "line": LATE_DELIVERY[0],
            "from": str(LATE_DELIVERY[1].date()),
            "to": str(LATE_DELIVERY[2].date()),
            "effect": "on-time rate drops from ~93% to ~20% for line 2 products, more partial deliveries",
        },
        {
            "id": "H4",
            "type": "weak night shift",
            "line": NIGHT_PENALTY[0],
            "shift": NIGHT_PENALTY[1],
            "effect": f"performance -{int(NIGHT_PENALTY[2] * 100)} points for the entire period",
        },
        {
            "id": "H5",
            "type": "calendar effects",
            "effect": "no production on Fridays and fixed Iranian holidays (incl. Nowruz 1-4 Farvardin), "
            "seasonal demand, +12% growth trend",
        },
    ]
    summary = {
        "seed": seed,
        "period": [str(START.date()), str(END.date())],
        "operating_days": len(days),
        "clean_row_counts": clean_counts,
        "raw_row_counts": {
            "raw_production": len(raw_prod),
            "raw_downtime_events": len(raw_ev),
            "raw_quality_defects": len(raw_def),
            "raw_sales_orders": len(raw_sales),
        },
        "injected_issue_counts": issues.groupby(["file", "issue_type"])
        .size()
        .reset_index(name="n")
        .to_dict(orient="records"),
        "hidden_events": hidden,
    }
    (gt / "generation_summary.json").write_text(
        json.dumps(summary, indent=2, default=str), encoding="utf-8", newline="\n"
    )

    print("Operating days:", len(days))
    print("Clean rows    :", clean_counts)
    print("Raw rows      :", summary["raw_row_counts"])
    print("Issues        :", len(issues), "injected")
    print("Output        :", out.resolve())


if __name__ == "__main__":
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument("--out", default="data", help="output folder (default: data)")
    ap.add_argument("--seed", type=int, default=42)
    args = ap.parse_args()
    generate(Path(args.out), args.seed)
