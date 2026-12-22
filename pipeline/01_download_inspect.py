"""
NYC Yellow Taxi — Ingestion & Quality Inspection
=================================================
Downloads Parquet files from the TLC (Taxi & Limousine Commission)
for Yellow Taxi trips from 2022 to 2024, inspects each file for
schema consistency and data quality issues, and generates two
CSV reports to support data cleaning decisions.

Reports generated:
    reports/schema_summary.csv  — row counts, column mismatches per file
    reports/quality_report.csv  — percentage of outliers and invalid records

Usage:
    pip install -q -r requirements.txt
    python pipeline/01_download_inspect.py
"""

from datetime import datetime
from pathlib import Path

import pandas as pd
import requests
from tqdm import tqdm

# ─────────────────────────────────────────────
# CONFIGURATION
# ─────────────────────────────────────────────

# Local folder where raw Parquet files will be saved
ROOT = Path(__file__).resolve().parents[1]
RAW_DIR = ROOT / "data"

# Folder where the inspection reports will be saved
REPORT_DIR = ROOT / "reports"

# Create folders if they don't exist
RAW_DIR.mkdir(parents=True, exist_ok=True)
REPORT_DIR.mkdir(parents=True, exist_ok=True)

# Base URL for TLC Parquet files
BASE_URL = "https://d37ci6vzurychx.cloudfront.net/trip-data"

# Years and months to download
YEARS  = [2022, 2023, 2024]
MONTHS = range(1, 13)  # range is exclusive at the end, so this gives 1–12

# Reference schema (based on 2023 onwards)
# Used to detect columns that are missing or unexpected in each file
EXPECTED_COLUMNS = {
    "VendorID", "tpep_pickup_datetime", "tpep_dropoff_datetime",
    "passenger_count", "trip_distance", "RatecodeID", "store_and_fwd_flag",
    "PULocationID", "DOLocationID", "payment_type", "fare_amount",
    "extra", "mta_tax", "tip_amount", "tolls_amount",
    "improvement_surcharge", "total_amount", "congestion_surcharge",
    "Airport_fee"
}

# ─────────────────────────────────────────────
# DOWNLOAD
# ─────────────────────────────────────────────

def build_url(year: int, month: int) -> str:
    """Builds the TLC download URL for a given year and month."""
    return f"{BASE_URL}/yellow_tripdata_{year}-{month:02d}.parquet"


def download_file(url: str, destination: Path) -> bool:
    """
    Downloads a single Parquet file with a progress bar.
    Returns True if the file was downloaded or already exists.
    Returns False if the file was not found (404) or an error occurred.
    """
    # Skip if file already exists (allows resuming interrupted downloads)
    if destination.exists():
        print(f"  [skip]       {destination.name} already exists.")
        return True

    try:
        response = requests.get(url, stream=True, timeout=60)

        # File not published yet (e.g. future months in 2024)
        if response.status_code == 404:
            print(f"  [not found]  {url}")
            return False

        response.raise_for_status()

        # Download in chunks and show progress bar
        total_size = int(response.headers.get("content-length", 0))
        with open(destination, "wb") as f, tqdm(
            total=total_size, unit="B", unit_scale=True,
            desc=destination.name, leave=False
        ) as progress_bar:
            for chunk in response.iter_content(chunk_size=8192):
                f.write(chunk)
                progress_bar.update(len(chunk))

        return True

    except Exception as e:
        print(f"  [error]      {url}: {e}")
        return False


def download_all() -> list[Path]:
    """
    Iterates over all year/month combinations and downloads each file.
    Returns a list of Paths for all successfully downloaded files.
    """
    downloaded = []

    for year in YEARS:
        for month in MONTHS:
            url         = build_url(year, month)
            destination = RAW_DIR / f"yellow_tripdata_{year}-{month:02d}.parquet"
            success     = download_file(url, destination)

            if success and destination.exists():
                downloaded.append(destination)

    return downloaded

# ─────────────────────────────────────────────
# SCHEMA INSPECTION
# ─────────────────────────────────────────────

def inspect_schema(path: Path) -> dict:
    """
    Reads a Parquet file and compares its columns against the reference schema.
    Returns a dict with row count, column count, missing and extra columns.
    """
    df = pd.read_parquet(path, engine="pyarrow")

    actual_cols  = set(df.columns)
    missing_cols = EXPECTED_COLUMNS - actual_cols  # in reference but not in file
    extra_cols   = actual_cols - EXPECTED_COLUMNS  # in file but not in reference

    return {
        "file":         path.name,
        "n_rows":       len(df),
        "n_cols":       len(actual_cols),
        "columns":      sorted(actual_cols),
        "missing_cols": sorted(missing_cols),
        "extra_cols":   sorted(extra_cols),
        "df":           df,
    }

# ─────────────────────────────────────────────
# QUALITY CHECKS
# ─────────────────────────────────────────────

def quality_check(info: dict) -> dict:
    """
    Runs a set of data quality checks on a Parquet file.
    Returns a dict with the percentage of problematic records per check.
    These percentages support the cleaning rules in 02_build_fct_trips.py.
    """
    df   = info["df"]
    name = info["file"]

    checks = {"file": name}

    # ── Null values ──────────────────────────────────────────────────────────
    # Calculates the percentage of null values per column
    null_pct = (df.isnull().sum() / len(df) * 100).round(2)
    for col, pct in null_pct.items():
        if pct > 0:
            checks[f"null_pct_{col}"] = pct

    # ── Trip distance outliers ───────────────────────────────────────────────
    if "trip_distance" in df.columns:
        # Trips with zero or negative distance (likely GPS errors)
        checks["trip_distance_zero_pct"]  = round((df["trip_distance"] <= 0).mean() * 100, 2)
        # Trips over 100 miles (likely data entry errors)
        checks["trip_distance_gt100_pct"] = round((df["trip_distance"] > 100).mean() * 100, 2)

    # ── Fare amount issues ───────────────────────────────────────────────────
    if "fare_amount" in df.columns:
        # Negative fares (likely chargebacks recorded as trips)
        checks["fare_negative_pct"] = round((df["fare_amount"] < 0).mean() * 100, 2)
        # Zero fares (suspicious — could be test rides or errors)
        checks["fare_zero_pct"]     = round((df["fare_amount"] == 0).mean() * 100, 2)

    # ── Total amount issues ──────────────────────────────────────────────────
    if "total_amount" in df.columns:
        checks["total_negative_pct"] = round((df["total_amount"] < 0).mean() * 100, 2)

    # ── Passenger count issues ───────────────────────────────────────────────
    if "passenger_count" in df.columns:
        # Zero passengers (no passenger recorded — flag as suspicious)
        checks["passenger_zero_pct"] = round((df["passenger_count"] == 0).mean() * 100, 2)
        # More than 6 passengers (exceeds standard taxi capacity)
        checks["passenger_gt6_pct"]  = round((df["passenger_count"] > 6).mean() * 100, 2)

    # ── Date consistency ─────────────────────────────────────────────────────
    if "tpep_pickup_datetime" in df.columns:
        # Records where the pickup year doesn't match the file's year
        # (e.g. 2019 records inside a 2022 file — common in TLC data)
        expected_year = int(name[16:20])
        wrong_year    = df["tpep_pickup_datetime"].dt.year != expected_year
        checks["wrong_year_pct"] = round(wrong_year.mean() * 100, 2)

    # ── Negative trip duration ───────────────────────────────────────────────
    if {"tpep_pickup_datetime", "tpep_dropoff_datetime"} <= set(df.columns):
        # Trips where dropoff is earlier than pickup (impossible — data error)
        neg_duration = (
            df["tpep_dropoff_datetime"] - df["tpep_pickup_datetime"]
        ).dt.total_seconds() < 0
        checks["negative_duration_pct"] = round(neg_duration.mean() * 100, 2)

    # ── Descriptive statistics for key numeric columns ───────────────────────
    for col in ["trip_distance", "fare_amount", "tip_amount", "total_amount"]:
        if col in df.columns:
            checks[f"{col}_mean"]   = round(df[col].mean(), 2)
            checks[f"{col}_median"] = round(df[col].median(), 2)
            checks[f"{col}_max"]    = round(df[col].max(), 2)

    return checks

# ─────────────────────────────────────────────
# REPORT GENERATION
# ─────────────────────────────────────────────

def generate_report(files: list[Path]):
    """
    Runs schema inspection and quality checks on all downloaded files.
    Saves two CSV reports and prints a summary to the terminal.
    """
    schema_rows  = []
    quality_rows = []

    print("\n📊 Inspecting files...")

    for path in sorted(files):
        print(f"  → {path.name}")
        try:
            info = inspect_schema(path)

            # Collect schema summary for this file
            schema_rows.append({
                "file":         info["file"],
                "n_rows":       info["n_rows"],
                "n_cols":       info["n_cols"],
                "missing_cols": "; ".join(info["missing_cols"]) or "none",
                "extra_cols":   "; ".join(info["extra_cols"])   or "none",
            })

            # Collect quality check results for this file
            quality_rows.append(quality_check(info))

        except Exception as e:
            print(f"    [error] {path.name}: {e}")

    # ── Save schema summary ──────────────────────────────────────────────────
    df_schema   = pd.DataFrame(schema_rows)
    schema_path = REPORT_DIR / "schema_summary.csv"
    df_schema.to_csv(schema_path, index=False)
    print(f"\n✅ Schema summary saved to: {schema_path}")

    # ── Save quality report ──────────────────────────────────────────────────
    df_quality   = pd.DataFrame(quality_rows).fillna(0)
    quality_path = REPORT_DIR / "quality_report.csv"
    df_quality.to_csv(quality_path, index=False)
    print(f"✅ Quality report saved to: {quality_path}")

    # ── Print terminal summary ───────────────────────────────────────────────
    print("\n" + "="*60)
    print("VOLUME SUMMARY")
    print("="*60)
    print(f"  Files processed : {len(df_schema)}")
    print(f"  Total records   : {df_schema['n_rows'].sum():,.0f}")
    print(f"  Period          : 2022-01 to 2024-12")

    print("\n" + "="*60)
    print("SCHEMA INCONSISTENCIES")
    print("="*60)
    schema_issues = df_schema[df_schema["missing_cols"] != "none"]
    if schema_issues.empty:
        print("  No missing columns — schemas are aligned ✅")
    else:
        print(schema_issues[["file", "missing_cols"]].to_string(index=False))

    print("\n" + "="*60)
    print("TOP QUALITY ISSUES (avg % across all files)")
    print("="*60)
    pct_cols = [c for c in df_quality.columns if c.endswith("_pct") or c.startswith("null_pct_")]
    if pct_cols:
        avg_issues = df_quality[pct_cols].mean().sort_values(ascending=False)
        for col, val in avg_issues[avg_issues > 0.1].items():
            print(f"  {col:<45} {val:.2f}%")

    return df_schema, df_quality

# ─────────────────────────────────────────────
# ENTRY POINT
# ─────────────────────────────────────────────

if __name__ == "__main__":
    print("=" * 60)
    print("NYC Yellow Taxi — Step 1: Ingestion & Inspection")
    print(f"Started at: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
    print("=" * 60)

    # Step 1 — Download all Parquet files from TLC
    print("\n📥 Downloading Parquet files from TLC...")
    files = download_all()

    # Step 2 — Inspect schemas and run quality checks
    if not files:
        print("\n⚠️  No files downloaded. Please check your internet connection.")
    else:
        generate_report(files)
        print("\n🏁 Done. Check the reports/ folder for inspection CSVs.")
