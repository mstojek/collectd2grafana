import "date"

option task = {
    name: "1. collectd_downsample_day_from_autogen",
    every: 1m,
    offset: 1m,
}

fromBucket = "collectd/autogen"
toBucket = "collectd/day"

// Optional spike guard in bytes/sec for byte counters (0.0 = disabled).
// Set e.g. 125000000.0 (1 Gbps = 125 MB/s) if collectd iptables counters glitch.
maxBytesPerSec = 0.0
previousWindow = 65s

stopTime = now()
startTime = date.sub(d: task.every, from: stopTime)
previousStartTime = date.sub(d: previousWindow, from: startTime)

isCounter = (r) =>
    r["type"] == "if_octets" or r["type"] == "ipt_bytes" or r["type"] == "if_packets"
        or r["type"] == "ipt_packets" or r["type"] == "disk_octets" or r["type"] == "disk_ops"
        or r["type"] == "disk_merged" or r["type"] == "disk_time" or r["type"] == "disk_io_time"
        or r["type"] == "dns_octets" or r["type"] == "dns_opcode" or r["type"] == "dns_qtype"
        or r["type"] == "dns_rcode" or r["type"] == "if_collisions" or r["type"] == "if_dropped"
        or r["type"] == "if_errors" or r["type"] == "if_rx_dropped" or r["type"] == "if_tx_dropped"

isByteCounter = (r) =>
    r["type"] == "if_octets" or r["type"] == "ipt_bytes" or r["type"] == "disk_octets"
        or r["type"] == "dns_octets"

all_data =
    from(bucket: fromBucket)
        |> range(start: startTime, stop: stopTime)
        |> filter(fn: (r) => r._field == "value")

// Gauges only (cumulative counters are stored as increase + *_rate, not raw cumulative mean/max/min)
gauge_data =
    all_data
        |> filter(fn: (r) => not isCounter(r: r))

previous_counters =
    from(bucket: fromBucket)
        |> range(start: previousStartTime, stop: startTime)
        |> filter(fn: (r) => r._field == "value" and isCounter(r: r))
        |> last()

current_counters =
    all_data
        |> filter(fn: isCounter)

counter_data =
    union(tables: [previous_counters, current_counters])
        |> window(every: inf)
        |> sort(desc: false, columns: ["_time"])

raw_increase =
    counter_data
        |> difference(nonNegative: true, initialZero: false)

counter_increase =
    if maxBytesPerSec > 0.0 then
        raw_increase
            |> filter(fn: (r) => not isByteCounter(r: r) or float(v: r._value) <= maxBytesPerSec * 65.0)
    else
        raw_increase

raw_rates =
    counter_data
        |> derivative(unit: 1s, nonNegative: true, initialZero: false)

counter_rates =
    if maxBytesPerSec > 0.0 then
        raw_rates
            |> filter(fn: (r) => not isByteCounter(r: r) or float(v: r._value) <= maxBytesPerSec)
    else
        raw_rates

gauge_data
    |> aggregateWindow(every: task.every, fn: mean, createEmpty: false)
    |> set(key: "aggregate", value: "mean")
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

gauge_data
    |> aggregateWindow(every: task.every, fn: max, createEmpty: false)
    |> set(key: "aggregate", value: "max")
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

gauge_data
    |> aggregateWindow(every: task.every, fn: min, createEmpty: false)
    |> set(key: "aggregate", value: "min")
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

counter_increase
    |> aggregateWindow(every: task.every, fn: sum, createEmpty: false)
    |> set(key: "aggregate", value: "increase")
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

counter_rates
    |> aggregateWindow(every: task.every, fn: mean, createEmpty: false)
    |> set(key: "aggregate", value: "mean_rate")
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

counter_rates
    |> aggregateWindow(every: task.every, fn: max, createEmpty: false)
    |> set(key: "aggregate", value: "max_rate")
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

counter_rates
    |> aggregateWindow(every: task.every, fn: min, createEmpty: false)
    |> set(key: "aggregate", value: "min_rate")
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)
