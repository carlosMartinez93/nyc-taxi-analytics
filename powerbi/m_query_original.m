let
    // Step 1 — Read all files from the local folder
    Source = Folder.Files("C:\path\to\nyc-taxi-analytics\data"),

    // Step 2 — Remove hidden system files (e.g. .DS_Store, thumbs.db)
    FilterHiddenFiles = Table.SelectRows(Source, each [Attributes]?[Hidden]? <> true),

    // Step 3 — Filter at file-name level BEFORE parsing any Parquet binary (performance)
    FilterFilesByYear = Table.SelectRows(FilterHiddenFiles, each
        Text.Contains([Name], "2022") or
        Text.Contains([Name], "2023") or
        Text.Contains([Name], "2024")
    ),

    // Step 4 — Apply the custom Transform File function to parse each Parquet binary
    InvokeTransformFunction = Table.AddColumn(FilterFilesByYear, "Transform File", each #"Transform File"([Content])),

    // Step 5 — Rename the default "Name" column to "Source.Name" for clarity
    RenameSourceColumn = Table.RenameColumns(InvokeTransformFunction, {"Name", "Source.Name"}),

    // Step 6 — Keep only the file name and the parsed table columns
    KeepRelevantColumns = Table.SelectColumns(RenameSourceColumn, {"Source.Name", "Transform File"}),

    // Step 7 — Expand the parsed Parquet table into individual columns
    ExpandParquetColumns = Table.ExpandTableColumn(KeepRelevantColumns, "Transform File", Table.ColumnNames(#"Transform File"(#"Sample File"))),

    // Step 8 — Set correct data types for all columns
    SetColumnTypes = Table.TransformColumnTypes(ExpandParquetColumns, {
        {"Source.Name",           type text},
        {"VendorID",              Int64.Type},
        {"tpep_pickup_datetime",  type datetime},
        {"tpep_dropoff_datetime", type datetime},
        {"passenger_count",       Int64.Type},
        {"trip_distance",         type number},
        {"RatecodeID",            Int64.Type},
        {"store_and_fwd_flag",    type text},
        {"PULocationID",          Int64.Type},
        {"DOLocationID",          Int64.Type},
        {"payment_type",          Int64.Type},
        {"fare_amount",           type number},
        {"extra",                 type number},
        {"mta_tax",               type number},
        {"tip_amount",            type number},
        {"tolls_amount",          type number},
        {"improvement_surcharge", type number},
        {"total_amount",          type number},
        {"congestion_surcharge",  type number},
        {"airport_fee",           type number}
    }),

    // Step 9 — Extract the year from the file name
    ExtractYear = Table.AddColumn(SetColumnTypes, "year", each Text.BetweenDelimiters([Source.Name], "tripdata_", "-"), type text),

    // Step 10 — Rename "Source.Name" to "FileName" for readability
    RenameFileName = Table.RenameColumns(ExtractYear, {{"Source.Name", "FileName"}}),

    // Step 11 — Remove trips with zero or negative distance (GPS errors or cancelled rides)
    FilterZeroDistance = Table.SelectRows(RenameFileName, each [trip_distance] > 0),

    // Step 12 — Remove trips with zero or negative fare (chargebacks or invalid records)
    FilterZeroFare = Table.SelectRows(FilterZeroDistance, each [fare_amount] > 0),

    // Step 13 — Remove trips with zero passengers (unregistered or test rides)
    FilterZeroPassengers = Table.SelectRows(FilterZeroFare, each [passenger_count] > 0),

    // Step 14 — Create date_key from pickup datetime (date only, for dim_time relationship)
    AddDateKey = Table.AddColumn(FilterZeroPassengers, "date_key", each Date.From([tpep_pickup_datetime]), type date),

    // Step 15 — Extract month number from pickup datetime (1–12)
    AddMonthNum = Table.AddColumn(AddDateKey, "month_num", each Date.Month([tpep_pickup_datetime])),

    // Step 16 — Extract day of month from pickup datetime (1–31)
    AddDay = Table.AddColumn(AddMonthNum, "day", each Date.Day([tpep_pickup_datetime])),

    // Step 17 — Extract hour of day from pickup datetime (0–23)
    AddHour = Table.AddColumn(AddDay, "hour", each Time.Hour([tpep_pickup_datetime])),

    // Step 18 — Extract weekday name from pickup datetime
    AddWeekday = Table.AddColumn(AddHour, "weekday", each Date.DayOfWeekName([tpep_pickup_datetime])),

    // Step 19 — Flag weekend trips (Saturday = 5, Sunday = 6 with Monday as week start)
    AddIsWeekend = Table.AddColumn(AddWeekday, "is_weekend", each if Date.DayOfWeek([tpep_pickup_datetime], Day.Monday) >= 5 then true else false),

    // Step 20 — Calculate trip duration in minutes
    AddTripDuration = Table.AddColumn(AddIsWeekend, "trip_duration_minutes", each Duration.TotalMinutes([tpep_dropoff_datetime] - [tpep_pickup_datetime])),

    // Step 21 — Keep only the columns needed for the data model
    KeepFinalColumns = Table.SelectColumns(AddTripDuration, {
        "FileName", "year", "date_key",
        "tpep_pickup_datetime", "tpep_dropoff_datetime",
        "month_num", "day", "hour", "weekday", "is_weekend",
        "trip_duration_minutes",
        "VendorID", "PULocationID", "DOLocationID", "RatecodeID",
        "passenger_count", "payment_type",
        "trip_distance", "fare_amount", "tip_amount", "tolls_amount", "total_amount"
    }),

    // Step 22 — Confirm final column types
    SetFinalTypes = Table.TransformColumnTypes(KeepFinalColumns, {
        {"FileName",              type text},
        {"year",                  type text},
        {"date_key",              type date},
        {"tpep_pickup_datetime",  type datetime},
        {"tpep_dropoff_datetime", type datetime},
        {"month_num",             Int64.Type},
        {"day",                   Int64.Type},
        {"hour",                  Int64.Type},
        {"weekday",               type text},
        {"is_weekend",            type logical},
        {"trip_duration_minutes", type number},
        {"VendorID",              Int64.Type},
        {"PULocationID",          Int64.Type},
        {"DOLocationID",          Int64.Type},
        {"RatecodeID",            Int64.Type},
        {"passenger_count",       Int64.Type},
        {"payment_type",          Int64.Type},
        {"trip_distance",         type number},
        {"fare_amount",           type number},
        {"tip_amount",            type number},
        {"tolls_amount",          type number},
        {"total_amount",          type number}
    })
in
    SetFinalTypes
