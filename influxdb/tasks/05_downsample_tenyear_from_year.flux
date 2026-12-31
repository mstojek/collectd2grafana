import "date"

option task = {
    name: "5. collectd_downsample_tenyear_from_year",
    every: 1d,
    offset: 5m,
}

fromBucket = "collectd/year"
toBucket = "collectd/tenyear"

stopTime = now()
startTime = date.sub(d: task.every, from: stopTime)

all_data =
    from(bucket: fromBucket)
        |> range(start: startTime, stop: stopTime)
        |> filter(fn: (r) => r._field == "value")

all_data
    |> filter(fn: (r) => r["aggregate"] == "mean" or r["aggregate"] == "mean_rate")
    |> aggregateWindow(every: task.every, fn: mean, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

all_data
    |> filter(fn: (r) => r["aggregate"] == "max" or r["aggregate"] == "max_rate")
    |> aggregateWindow(every: task.every, fn: max, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

all_data
    |> filter(fn: (r) => r["aggregate"] == "min" or r["aggregate"] == "min_rate")
    |> aggregateWindow(every: task.every, fn: min, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

all_data
    |> filter(fn: (r) => r["aggregate"] == "increase")
    |> aggregateWindow(every: task.every, fn: sum, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)
