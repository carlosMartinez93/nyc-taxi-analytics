-- Reproduces every number in the README "Findings" section.
-- Run from the repository root:  duckdb -c ".read analysis/findings.sql"
-- Run from the repository root:  python analysis/run_findings.py
-- Inputs
--   data/fct_trips.parquet            built by pipeline/02_build_fct_trips.py
--   data/taxi_zone/taxi_zone_lookup.csv
--   data/weather/nyc_weather_2022_2024.csv

CREATE OR REPLACE TEMP VIEW trips AS
SELECT * FROM read_parquet('data/fct_trips.parquet');

CREATE OR REPLACE TEMP VIEW zones AS
SELECT * FROM read_csv('data/taxi_zone/taxi_zone_lookup.csv');

CREATE OR REPLACE TEMP VIEW weather AS
SELECT DATE AS date_key, PRCP AS rain_in, SNOW AS snow_in, (TMAX + TMIN) / 2.0 AS temp_f
FROM read_csv('data/weather/nyc_weather_2022_2024.csv');

-- Unit-economics queries also drop trips under 1 minute, over 3 hours or over $1,000.
-- (fct_trips already excludes trips over 100 miles.)
CREATE OR REPLACE TEMP VIEW trips_econ AS
SELECT * FROM trips
WHERE trip_duration_minutes BETWEEN 1 AND 180
  AND total_amount <= 1000;

-- F0. Yearly KPIs
SELECT year, count(*) AS trips, sum(total_amount) / 1e6 AS revenue_musd,
       avg(fare_amount) AS avg_fare, avg(total_amount) AS avg_total,
       sum(total_amount) / sum(trip_distance) AS revenue_per_mile
FROM trips GROUP BY ROLLUP (year) ORDER BY year NULLS LAST;

-- F1. Trips and revenue by booking channel (payment_type = 0 is Flex Fare)
SELECT year, CASE WHEN payment_type = 0 THEN 'Flex Fare' ELSE 'Metered' END AS channel,
       count(*) AS trips, sum(total_amount) / 1e6 AS revenue_musd, avg(fare_amount) AS avg_fare
FROM trips GROUP BY 1, 2 ORDER BY 2, 1;

-- F1b. Flex Fare share of pickups by borough, 2024
SELECT z.Borough, count(*) AS trips, 100.0 * count(*) / sum(count(*)) OVER () AS trips_pct,
       count(*) FILTER (payment_type = 0) AS flex_trips,
       100.0 * count(*) FILTER (payment_type = 0) / count(*) AS flex_share_pct
FROM trips t JOIN zones z ON z.LocationID = t.PULocationID
WHERE year = '2024' GROUP BY 1 ORDER BY trips DESC;

-- F1c. Flex Fare vs metered unit economics, 2024
SELECT payment_type = 0 AS is_flex, count(*) AS trips,
       60.0 * sum(total_amount - tolls_amount) / sum(trip_duration_minutes) AS revenue_per_occupied_hour,
       100.0 * count(*) FILTER (tip_amount > 0) / count(*) AS trips_with_tip_pct
FROM trips_econ WHERE year = '2024' GROUP BY 1 ORDER BY 1;

-- F2. Airports vs Manhattan, 2024: share of trips/revenue and revenue per mile / per occupied hour
SELECT CASE WHEN t.PULocationID = 132 THEN 'JFK'
            WHEN t.PULocationID = 138 THEN 'LaGuardia'
            WHEN z.Borough = 'Manhattan' THEN 'Manhattan' ELSE 'Other' END AS pickup_area,
       100.0 * count(*) / sum(count(*)) OVER ()                          AS trips_pct,
       100.0 * sum(total_amount) / sum(sum(total_amount)) OVER ()        AS revenue_pct,
       sum(total_amount) / sum(trip_distance)                            AS revenue_per_mile,
       60.0 * sum(total_amount - tolls_amount) / sum(trip_duration_minutes) AS revenue_per_occupied_hour,
       avg(trip_duration_minutes)                                        AS avg_minutes,
       avg(total_amount - tolls_amount)                                  AS avg_total_ex_tolls
FROM trips_econ t JOIN zones z ON z.LocationID = t.PULocationID
WHERE year = '2024' GROUP BY 1 ORDER BY 2 DESC;

-- F2b. Airport imbalance, 2024: pickups vs drop-offs
SELECT count(*) FILTER (PULocationID = 132) AS jfk_pickups, count(*) FILTER (DOLocationID = 132) AS jfk_dropoffs,
       count(*) FILTER (PULocationID = 138) AS lga_pickups, count(*) FILTER (DOLocationID = 138) AS lga_dropoffs
FROM trips WHERE year = '2024';

-- F3. Demand peaks, 2024: trips per calendar day by hour, weekday vs weekend
SELECT hour,
       count(*) FILTER (NOT is_weekend) / (count(DISTINCT date_key) FILTER (NOT is_weekend)) AS weekday_trips,
       count(*) FILTER (is_weekend)     / (count(DISTINCT date_key) FILTER (is_weekend))     AS weekend_trips
FROM trips WHERE year = '2024' GROUP BY 1 ORDER BY 1;

SELECT weekday, hour, count(*) AS trips, count(*) / count(DISTINCT date_key) AS trips_per_day
FROM trips WHERE year = '2024' GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 5;

-- F4. Seasonality, 2024: revenue per day (removes the short-February effect)
SELECT month_num, sum(total_amount) / 1e6 AS revenue_musd,
       sum(total_amount) / count(DISTINCT date_key) / 1e6 AS revenue_per_day_musd
FROM trips WHERE year = '2024' GROUP BY 1 ORDER BY 1;

-- F5. Rain and snow: each day against the average of the same year, month and weekday
WITH daily AS (
    SELECT date_key, count(*) AS trips, sum(total_amount) AS revenue FROM trips GROUP BY 1
), indexed AS (
    SELECT w.*, d.trips / avg(d.trips) OVER s - 1 AS trips_dev, d.revenue / avg(d.revenue) OVER s - 1 AS revenue_dev
    FROM daily d JOIN weather w USING (date_key)
    WINDOW s AS (PARTITION BY year(d.date_key), month(d.date_key), dayofweek(d.date_key))
)
SELECT CASE WHEN snow_in >= 1 THEN 'snow >= 1 in' WHEN rain_in = 0 THEN 'dry'
            WHEN rain_in < 0.25 THEN 'rain < 0.25 in' WHEN rain_in < 1 THEN 'rain 0.25-1 in'
            ELSE 'rain >= 1 in' END AS day_type,
       count(*) AS days, 100 * avg(trips_dev) AS trips_vs_typical_pct, 100 * avg(revenue_dev) AS revenue_vs_typical_pct
FROM indexed GROUP BY 1 ORDER BY 1;

-- F6. Payment mix by year; tips exist in the data for card trips only
SELECT year, 100.0 * count(*) FILTER (payment_type = 1) / count(*) AS card_trips_pct,
       100.0 * sum(total_amount) FILTER (payment_type = 1) / sum(total_amount) AS card_revenue_pct,
       100.0 * count(*) FILTER (payment_type = 0) / count(*)       AS flex_trips_pct,
       100.0 * count(*) FILTER (payment_type = 2) / count(*)       AS cash_trips_pct,
       100.0 * sum(tip_amount) FILTER (payment_type = 1) / sum(fare_amount) FILTER (payment_type = 1) AS card_tip_pct_of_fare
FROM trips GROUP BY 1 ORDER BY 1;

-- F7. Rate codes, 2024
SELECT RatecodeID, count(*) AS trips, avg(fare_amount) AS avg_fare, avg(trip_distance) AS avg_miles,
       sum(total_amount) / sum(trip_distance) AS revenue_per_mile,
       60.0 * sum(total_amount - tolls_amount) / sum(trip_duration_minutes) AS revenue_per_occupied_hour
FROM trips_econ WHERE year = '2024' GROUP BY 1 ORDER BY 2 DESC;

-- F8. Top pickup and drop-off zones by revenue, 2024 (Geography page)
SELECT z.Zone AS pickup_zone, count(*) AS trips, sum(total_amount) / 1e6 AS revenue_musd
FROM trips t JOIN zones z ON z.LocationID = t.PULocationID
WHERE year = '2024' GROUP BY 1 ORDER BY 3 DESC LIMIT 3;

SELECT z.Zone AS dropoff_zone, count(*) AS trips, sum(total_amount) / 1e6 AS revenue_musd
FROM trips t JOIN zones z ON z.LocationID = t.DOLocationID
WHERE year = '2024' GROUP BY 1 ORDER BY 3 DESC LIMIT 3;

-- F9. Share of rows left out of the unit-economics queries
SELECT 100.0 * (1 - (SELECT count(*) FROM trips_econ) / (SELECT count(*) FROM trips)) AS excluded_pct;
