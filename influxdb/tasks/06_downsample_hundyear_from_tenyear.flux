import "date"

option task = {
    name: "6. collectd_downsample_hundyear_from_tenyear",
    every: 1w,
    offset: 6m,
}

fromBucket = "collectd/tenyear"
toBucket = "collectd/hundyear"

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
