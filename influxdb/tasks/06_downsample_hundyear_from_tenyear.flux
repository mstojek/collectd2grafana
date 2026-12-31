option task = {
    name: "6. collectd_downsample_hundyear_from_tenyear",
    every: 1w,
    offset: 6m,
}

fromBucket = "collectd/tenyear"
toBucket = "collectd/hundyear"

isCounter = (r) =>
    r["type"] == "if_octets" or r["type"] == "ipt_bytes" or r["type"] == "if_packets"
        or r["type"] == "ipt_packets" or r["type"] == "disk_octets" or r["type"] == "dns_octets"
        or r["type"] == "dns_opcode" or r["type"] == "dns_qtype" or r["type"] == "dns_rcode"
        or r["type"] == "if_collisions" or r["type"] == "if_rx_dropped" or r["type"] == "if_tx_dropped"

all_data =
    from(bucket: fromBucket)
        |> range(start: -task.every)
        |> filter(fn: (r) => r._field == "value")

counter_data =
    all_data
        |> filter(fn: isCounter)

all_data
    |> filter(fn: (r) => r["aggregate"] == "mean")
    |> aggregateWindow(every: task.every, fn: mean, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

all_data
    |> filter(fn: (r) => r["aggregate"] == "max")
    |> aggregateWindow(every: task.every, fn: max, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

all_data
    |> filter(fn: (r) => r["aggregate"] == "min")
    |> aggregateWindow(every: task.every, fn: min, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

counter_data
    |> filter(fn: (r) => r["aggregate"] == "increase")
    |> aggregateWindow(every: task.every, fn: sum, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

counter_data
    |> filter(fn: (r) => r["aggregate"] == "mean_rate")
    |> aggregateWindow(every: task.every, fn: mean, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

counter_data
    |> filter(fn: (r) => r["aggregate"] == "max_rate")
    |> aggregateWindow(every: task.every, fn: max, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)

counter_data
    |> filter(fn: (r) => r["aggregate"] == "min_rate")
    |> aggregateWindow(every: task.every, fn: min, createEmpty: false)
    |> set(key: "rollup_interval", value: string(v: task.every))
    |> to(bucket: toBucket)
