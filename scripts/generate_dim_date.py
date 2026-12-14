#!/usr/bin/env python3
"""
Generate sql/03_load_dim_date.sql: the rows of dwh.dim_date (Gregorian + Jalali calendar).

Why a script: the Jalali calendar is not available in T-SQL, and a generated, committed SQL file
makes the load repeatable (run the script again and the file must not change).

Conventions (must match sql/01_create_dimensions.sql and docs/data_model.md)
  date_key            yyyymmdd as integer
  day_of_week_number  1 = Saturday ... 7 = Friday (the plant works Saturday to Thursday)
  is_weekend          1 on Friday
  is_holiday          1 on the fixed (solar) official Iranian holidays only:
                      1-4 Farvardin (Nowruz), 12-13 Farvardin, 14-15 Khordad, 22 Bahman.
                      Lunar religious holidays move every year and are NOT included.
                      They can be added later from an official list.

Usage:
    python scripts/generate_dim_date.py [--start 2024-01-01] [--end 2027-12-31] [--out sql/03_load_dim_date.sql]
"""
from __future__ import annotations

import argparse
from datetime import date, timedelta
from pathlib import Path

JALALI_MONTHS = ["Farvardin", "Ordibehesht", "Khordad", "Tir", "Mordad", "Shahrivar",
                 "Mehr", "Aban", "Azar", "Dey", "Bahman", "Esfand"]
MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August",
          "September", "October", "November", "December"]
DAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]  # python weekday() order
FIXED_HOLIDAYS = {(1, 1), (1, 2), (1, 3), (1, 4), (1, 12), (1, 13), (3, 14), (3, 15), (11, 22)}  # (jalali month, day)
CHUNK = 500  # rows per INSERT (T-SQL allows at most 1000 per VALUES list)


def gregorian_to_jalali(gy: int, gm: int, gd: int) -> tuple[int, int, int]:
    """Arithmetic 33-year-cycle conversion; valid for the years used in this project."""
    g_d_m = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]
    gy2 = gy + 1 if gm > 2 else gy
    days = (355666 + 365 * gy + (gy2 + 3) // 4 - (gy2 + 99) // 100 + (gy2 + 399) // 400
            + gd + g_d_m[gm - 1])
    jy = -1595 + 33 * (days // 12053)
    days %= 12053
    jy += 4 * (days // 1461)
    days %= 1461
    if days > 365:
        jy += (days - 1) // 365
        days = (days - 1) % 365
    if days < 186:
        jm, jd = 1 + days // 31, 1 + days % 31
    else:
        jm, jd = 7 + (days - 186) // 30, 1 + (days - 186) % 30
    return jy, jm, jd


def build_row(d: date) -> tuple:
    jy, jm, jd = gregorian_to_jalali(d.year, d.month, d.day)
    dow = (d.weekday() + 2) % 7 + 1          # Saturday = 1 ... Friday = 7
    return (
        d.year * 10000 + d.month * 100 + d.day,
        d.isoformat(),
        d.year,
        (d.month - 1) // 3 + 1,
        d.month,
        MONTHS[d.month - 1],
        d.day,
        dow,
        DAYS[d.weekday()],
        d.isocalendar().week,
        1 if dow == 7 else 0,
        1 if (jm, jd) in FIXED_HOLIDAYS else 0,
        jy,
        jm,
        JALALI_MONTHS[jm - 1],
        jd,
        f"{jy:04d}-{jm:02d}",
    )


def sql_value(v) -> str:
    if isinstance(v, str):
        return "N'" + v.replace("'", "''") + "'"
    return str(v)


COLUMNS = ["date_key", "full_date", "year", "quarter", "month_number", "month_name", "day_of_month",
           "day_of_week_number", "day_name", "iso_week", "is_weekend", "is_holiday",
           "jalali_year", "jalali_month_number", "jalali_month_name", "jalali_day", "jalali_year_month"]


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--start", default="2024-01-01")
    ap.add_argument("--end", default="2027-12-31")
    ap.add_argument("--out", default="sql/03_load_dim_date.sql")
    args = ap.parse_args()

    d0, d1 = date.fromisoformat(args.start), date.fromisoformat(args.end)
    rows = [build_row(d0 + timedelta(days=i)) for i in range((d1 - d0).days + 1)]
    quoted = ", ".join(f"[{c}]" for c in COLUMNS)

    out = [
        "/*",
        "  03_load_dim_date.sql",
        f"  GENERATED FILE: do not edit by hand. Regenerate with: python scripts/generate_dim_date.py",
        f"  Range: {d0} to {d1} ({len(rows)} days). Safe to run more than once (existing keys are skipped).",
        "*/",
        "USE ManufacturingBI;",
        "GO",
        "",
    ]
    for i in range(0, len(rows), CHUNK):
        chunk = rows[i:i + CHUNK]
        values = ",\n".join("    (" + ", ".join(sql_value(v) for v in r) + ")" for r in chunk)
        out += [
            f"INSERT dwh.dim_date ({quoted})",
            f"SELECT v.* FROM (VALUES",
            values,
            f") AS v ({quoted})",
            "WHERE NOT EXISTS (SELECT 1 FROM dwh.dim_date AS d WHERE d.date_key = v.date_key);",
            "GO",
            "",
        ]
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text("\n".join(out), encoding="utf-8", newline="\n")
    print(f"Wrote {args.out}: {len(rows)} rows ({d0} to {d1})")


if __name__ == "__main__":
    main()
