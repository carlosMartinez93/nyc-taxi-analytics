"""
Build fct_trips.parquet from raw NYC TLC Yellow Taxi files.
Reads all yellow_tripdata_*.parquet from INPUT_FOLDER,
applies cleaning and enrichment, writes a single consolidated Parquet.
"""

import time
from pathlib import Path

import duckdb

# --- Configuration ---------------------------------------------------------
DATA_DIR = Path(__file__).resolve().parents[1] / "data"
INPUT_FOLDER = DATA_DIR.as_posix()
OUTPUT_FILE = (DATA_DIR / "fct_trips.parquet").as_posix()

# --- Run -------------------------------------------------------------------
print("Starting build...")
start = time.time()

con = duckdb.connect()

con.execute(f"""
    COPY (
        SELECT
            VendorID,
            tpep_pickup_datetime,
            tpep_dropoff_datetime,
            passenger_count,
            trip_distance,
            COALESCE(RatecodeID, 99)                                      AS RatecodeID,  -- 99 = unknown (TLC dictionary)
            PULocationID,
            DOLocationID,
            payment_type,
            fare_amount,
            tip_amount,
            tolls_amount,
            total_amount,

            -- Enrichment columns
            CAST(tpep_pickup_datetime AS DATE)                            AS date_key,
            CAST(EXTRACT(year  FROM tpep_pickup_datetime) AS VARCHAR)     AS year,
            EXTRACT(month FROM tpep_pickup_datetime)                      AS month_num,
            EXTRACT(day   FROM tpep_pickup_datetime)                      AS day,
            EXTRACT(hour  FROM tpep_pickup_datetime)                      AS hour,
            dayname(tpep_pickup_datetime)                                 AS weekday,
            CASE WHEN dayofweek(tpep_pickup_datetime) IN (0, 6)
                 THEN TRUE ELSE FALSE END                                 AS is_weekend,
            date_diff('minute', tpep_pickup_datetime, tpep_dropoff_datetime)
                                                                          AS trip_duration_minutes

        FROM read_parquet('{INPUT_FOLDER}/yellow_tripdata_*.parquet', union_by_name = true)

        -- Flex Fare trips (payment_type = 0) always have a NULL passenger_count: keep them
        WHERE trip_distance > 0 AND trip_distance <= 100
          AND fare_amount   > 0
          AND (passenger_count > 0 OR passenger_count IS NULL)
          AND EXTRACT(year FROM tpep_pickup_datetime) IN (2022, 2023, 2024)
    )
    TO '{OUTPUT_FILE}'
    (FORMAT PARQUET, COMPRESSION ZSTD)
""")

# --- Quick summary ---------------------------------------------------------
total_rows = con.execute(f"SELECT COUNT(*) FROM read_parquet('{OUTPUT_FILE}')").fetchone()[0]
elapsed    = time.time() - start

print(f"Done in {elapsed:.1f}s")
print(f"Total rows: {total_rows:,}")
print(f"Output:     {OUTPUT_FILE}")
