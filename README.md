# NYC Yellow Taxi Analytics: where should a fleet put its cabs?

Analysis of 114 million NYC yellow taxi trips (2022–2024) combined with NOAA daily weather, built with Python, DuckDB and Power BI. It answers one operational question: **where, when and through which channel does a cab earn the most?**

![Executive Overview page of the Power BI report](assets/01_executive_overview.png)

**Key takeaways**

- Growth in 2024 came from app-booked, upfront-price trips. They grew from 1.0M to 3.7M, while metered trips stayed flat (+0.1%).
- JFK and LaGuardia are 8% of trips and 21% of revenue. They look weak per mile but beat Manhattan per occupied hour.
- Rain does not move daily demand once month and weekday are accounted for. Snow does (−15%, on only 9 days).

---

## Problem

A fleet operator or mobility app decides every day how many cabs to put on the road, where to stage them and which bookings to prioritise. This project uses public trip records to answer:

1. Is demand growing, and through which channel?
2. Which pickup areas pay best for the driver's time, not only per trip?
3. When does demand peak by hour, weekday and month?
4. Should bad weather change the staffing plan?

## Data

| Source | Content | Volume |
|---|---|---|
| [NYC TLC Trip Records](https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page) | Yellow taxi trips, 36 monthly Parquet files | 119.1M raw rows |
| NOAA, Central Park station (USW00094728) | Daily rain, snow, max/min temperature | 1,096 days |
| TLC Taxi Zone Lookup | Zone → borough | 265 zones |

**From 119.1M to 114.0M trips.** The pipeline keeps trips with a distance above 0 and up to 100 miles, a positive fare, a 2022–2024 pickup date and a passenger count that is either above 0 or missing.

**Why missing passenger counts stay.** TLC leaves `passenger_count` empty on every Flex Fare trip (`payment_type = 0`). A first version of this project filtered `passenger_count > 0`, which silently dropped that whole channel and made 2024 look flat (+0.1%) instead of growing 7.4%. These trips also have no rate code, so they are labelled 99 (unknown).

**Definitions.** Revenue is `total_amount`: fare, tips paid by card, tolls, taxes and surcharges. It is what passengers paid, not driver income. Revenue per occupied hour excludes tolls, and also excludes trips under 1 minute, over 3 hours or over $1,000 (0.3% of rows). It does not include waiting or empty driving, which TLC data does not record.

## Findings

Figures are for 2024 unless stated. Every number is reproduced by [`analysis/findings.sql`](analysis/findings.sql).

### 1. All the growth came from app-booked trips

| Valid trips | 2022 | 2023 | 2024 | 2023→24 |
|---|---|---|---|---|
| Metered | 36.8M | 35.6M | 35.6M | +0.1% |
| Flex Fare | 1.3M | 1.0M | 3.7M | +266% |
| **Total** | **38.1M** | **36.6M** | **39.3M** | **+7.4%** |

Flex Fare trips are booked in an app at an upfront price. They explain 99% of the net increase. The channel matters most outside the core: 46% of Brooklyn pickups and 40% of Bronx pickups in 2024, against 9% in Manhattan.

More trips does not mean better-paid trips. Flex Fare shows $86 of recorded revenue per occupied hour, against $101 for metered trips. Part of the gap may be tips: only 17% of Flex Fare trips have one recorded, against 79% of metered trips.

### 2. Airports pay less per mile but more per hour

| Pickup area | Share of trips | Share of revenue | Revenue / mile | Revenue / occupied hour |
|---|---|---|---|---|
| Manhattan | 88.9% | 74.3% | $9.87 | $97.53 |
| JFK | 4.7% | 13.6% | $5.16 | $108.28 |
| LaGuardia | 3.2% | 7.6% | $7.06 | $121.15 |

Revenue per mile alone would send cabs away from the airports. Airport trips are faster, so each occupied hour earns 11% (JFK) and 24% (LaGuardia) more than in Manhattan. The margin is thin: about 5 extra unpaid minutes per JFK trip, or 8 per LaGuardia trip, cancels it.

Flow is also one-sided. JFK has 4.5 pickups for every drop-off and LaGuardia has 2.7, so many cabs must arrive without a passenger recorded in this data.

![Geography page of the Power BI report](assets/03_geography.png)

### 3. Demand peaks at 5–7 PM midweek and after midnight on weekends

- The busiest slot is Thursday 6–7 PM, with about 8,800 trips per day. Wednesday and Tuesday at the same hour come next.
- Between midnight and 1 AM, weekend days have 2.8 times the trips of weekdays (5,774 vs 2,041 per day).
- October is the best month at $3.46M per day, 29% above August and 38% above January.

![Time Trends page of the Power BI report](assets/02_time_trends.png)

### 4. Rain is not a demand signal; snow might be

Each day was compared with the average for the same year, month and weekday. Rainy days stay within about 1% of normal trips and revenue. Even the 35 days with an inch of rain or more are only 2% above normal. Days with an inch or more of snow fall 15%, but there were only 9 of them in three years.

### 5. The 2023 revenue jump was price, not volume

Revenue rose 28% in 2023 while trips fell 3.9%. The average fare went from $14.87 to $19.84 after TLC's [December 2022 fare increase](https://www.nyc.gov/assets/tlc/downloads/pdf/industry-notices/industry_notice_22_02_english.pdf). In 2024 it was the reverse: the average fare stayed at $19.84 and revenue grew 6.2% on volume.

![Trip Economics page of the Power BI report](assets/04_trip_economics.png)

## Recommendations

| # | Recommendation | Based on | Track | Main risk |
|---|---|---|---|---|
| 1 | Pilot app-booked upfront fares to fill idle time, starting with Brooklyn and the Bronx | Finding 1 | Flex share of trips; revenue per hour vs metered | Recorded revenue per occupied hour is 14% lower than metered; it pays off only if it cuts idle time. Commissions are not in this data |
| 2 | Send cabs to the airports only while the queue is short: stop when extra unpaid time passes about 5 min (JFK) or 8 min (LaGuardia) per trip | Finding 2 | Queue time and empty miles per airport trip | Thresholds assume average trips; calibrate with fleet GPS |
| 3 | Judge drivers and zones by revenue per hour, not per mile | Finding 2 | Revenue per shift hour | Needs shift data to include idle time |
| 4 | Fill shifts first at 5–7 PM Tuesday–Thursday and midnight–2 AM on weekends; schedule maintenance in January and August | Finding 3 | Trips per active cab by hour | Trips show served demand, not unmet demand |
| 5 | Do not add cabs because rain is forecast; review the plan for snow only | Finding 4 | Trips vs same-weekday average | Few snow days; hourly effects not tested |

---

## How it was built

```
36 TLC Parquet files
   → pipeline/01_download_inspect.py    download, schema and quality reports
   → pipeline/02_build_fct_trips.py     filters + derived columns in DuckDB
   → data/fct_trips.parquet             114M rows, ZSTD
   → Power BI star schema               + dim_weather, dim_zone, dim_time...
```

The first version did the cleaning in Power Query and took about 18 minutes to refresh. Moving it to DuckDB cut that to a 45-second build plus a refresh of about 2 minutes, on the same machine (measured on the first 108M-row version, before Flex Fare trips were added). The original query is kept in [`powerbi/m_query_original.m`](powerbi/m_query_original.m).

**Model.** `fct_trips` at one row per trip, with `dim_time`, `dim_zone`, `dim_payment`, `dim_vendor`, `dim_ratecode` and `dim_weather`. Pickup zone is the active relationship; drop-off zone uses `USERELATIONSHIP`. Average temperature is computed as (TMAX + TMIN) / 2, because the station's `TAVG` field is empty.

**Power BI features.** Time intelligence, field parameters, calculation groups, conditional formatting, row-level security by borough and DAX user-defined functions. The model and measures are readable as text in [`powerbi/`](powerbi/). The `.pbix` is 2.3 GB, above GitHub's limits, so the repository has the project files and a [PDF export](docs/nyc-taxi-report.pdf). To open the report, run the pipeline, open `powerbi/nyc-yellow-taxi-analytics.pbip`, point the three file sources in Power Query to your local `data/` folder and refresh. Tip rate in the report counts card payments only, because cash tips are not recorded.

## Reproduce

```bash
git clone https://github.com/carlosMartinez93/nyc-taxi-analytics.git
cd nyc-taxi-analytics
pip install -q -r requirements.txt
python pipeline/01_download_inspect.py   # downloads about 2 GB
python pipeline/02_build_fct_trips.py
python analysis/run_findings.py          # prints every number above
```

## Next steps

- Add fleet or GPS data to measure waiting and empty driving, which would turn the airport thresholds into real rules.
- Test the weather effect by hour instead of by day.

## Author

Carlos Martinez, Analytics Engineer · [GitHub](https://github.com/carlosMartinez93)
