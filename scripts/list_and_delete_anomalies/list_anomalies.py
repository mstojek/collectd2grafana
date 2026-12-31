#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = [
#   "influxdb-client>=1.36.0",
# ]
# ///
"""Find and optionally delete anomalous spike samples from InfluxDB 2 buckets.

Usage:
    uv run scripts/list_and_delete_anomalies/list_anomalies.py --dry-run
    uv run scripts/list_and_delete_anomalies/list_anomalies.py --link-speed-mbps 300
    python3 scripts/list_and_delete_anomalies/list_anomalies.py
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path

import influxdb_client
from influxdb_client.rest import ApiException

# Allow running from any working directory while importing sibling config.py
sys.path.insert(0, str(Path(__file__).resolve().parent))

import config

KNOWN_SERIES_TAGS: tuple[str, ...] = (
    "host",
    "instance",
    "type",
    "aggregate",
    "bucket",
    "rollup_interval",
    "type_instance",
    "from_bucket",
    "aggregate_script_name",
)


@dataclass(frozen=True)
class Anomaly:
    bucket: str
    time: datetime
    measurement: str
    value: float
    unit_hint: str
    tags: dict[str, str]


def _flux_or_filter(column: str, values: list[str]) -> str:
    if not values:
        return "true"
    parts = [f'r["{column}"] == "{v}"' for v in values]
    return "(" + " or ".join(parts) + ")"


def _compute_max_rate_bytes_per_sec(
    link_speed_mbps: float, margin_percent: float
) -> float:
    return (link_speed_mbps * 1_000_000.0 / 8.0) * (1.0 + margin_percent / 100.0)


def scan_anomalies(
    *,
    influx_url: str,
    influx_token: str,
    influx_org: str,
    buckets: list[str],
    start: str,
    max_rate_bps_bytes: float,
    max_wifi_percent: float,
) -> list[Anomaly]:
    """Query configured InfluxDB buckets and return all matching anomalies."""
    anomalies: list[Anomaly] = []

    host_filter = _flux_or_filter("host", config.HOSTS_TO_CHECK)
    instance_filter = _flux_or_filter("instance", config.INSTANCES_TO_CHECK)

    wifi_host_filter = _flux_or_filter("host", config.WIFI_HOSTS_TO_CHECK)
    wifi_instance_filter = _flux_or_filter("instance", config.WIFI_INSTANCES_TO_CHECK)
    wifi_ti_filter = _flux_or_filter(
        "type_instance", config.WIFI_TYPE_INSTANCES_TO_CHECK
    )

    with influxdb_client.InfluxDBClient(
        url=influx_url, token=influx_token, org=influx_org
    ) as client:
        query_api = client.query_api()

        for bucket in buckets:
            print(f"\n--- Checking bucket: {bucket} ---")
            bucket_count = 0

            flux_query_traffic = f'''
from(bucket: "{bucket}")
  |> range(start: {start})
  |> filter(fn: (r) => r["_measurement"] == "iptables_value")
  |> filter(fn: (r) => r["_field"] == "value")
  |> filter(fn: (r) => {host_filter})
  |> filter(fn: (r) => {instance_filter})
  |> filter(fn: (r) => r["type"] == "ipt_bytes")
  |> filter(fn: (r) =>
      (r["aggregate"] == "max_rate" and r._value > {max_rate_bps_bytes}) or
      (r["aggregate"] == "min_rate" and r._value > {max_rate_bps_bytes}) or
      (r["aggregate"] == "mean_rate" and r._value > {max_rate_bps_bytes}))
'''

            flux_query_wifi = f'''
from(bucket: "{bucket}")
  |> range(start: {start})
  |> filter(fn: (r) => r["_measurement"] == "wifi_radio_value")
  |> filter(fn: (r) => r["_field"] == "value")
  |> filter(fn: (r) => r["type"] == "percent")
  |> filter(fn: (r) => {wifi_host_filter})
  |> filter(fn: (r) => {wifi_instance_filter})
  |> filter(fn: (r) => {wifi_ti_filter})
  |> filter(fn: (r) => r._value > {max_wifi_percent})
'''

            tables_traffic = query_api.query(query=flux_query_traffic, org=influx_org)
            tables_wifi = query_api.query(query=flux_query_wifi, org=influx_org)

            for unit_hint, tables in (
                ("bytes/s", tables_traffic),
                ("%", tables_wifi),
            ):
                for table in tables:
                    for record in table.records:
                        tags_for_deletion = {
                            k: str(v)
                            for k, v in record.values.items()
                            if k in KNOWN_SERIES_TAGS and v is not None
                        }
                        anomaly = Anomaly(
                            bucket=bucket,
                            time=record.get_time(),
                            measurement=str(record.get_measurement()),
                            value=float(record.get_value()),
                            unit_hint=unit_hint,
                            tags=tags_for_deletion,
                        )
                        anomalies.append(anomaly)
                        bucket_count += 1

                        if unit_hint == "bytes/s":
                            mbps = anomaly.value * 8.0 / 1_000_000.0
                            val_str = f"{anomaly.value:,.2f} B/s ({mbps:,.2f} Mbps)"
                        else:
                            val_str = f"{anomaly.value:.2f}%"

                        print(
                            f"  [ANOMALY] {anomaly.time.isoformat()} | "
                            f"host={anomaly.tags.get('host')} | "
                            f"meas={anomaly.measurement} | "
                            f"inst={anomaly.tags.get('instance')} | "
                            f"ti={anomaly.tags.get('type_instance')} | "
                            f"agg={anomaly.tags.get('aggregate')} | "
                            f"value={val_str}"
                        )

            if bucket_count == 0:
                print("  No anomalies found.")
            else:
                print(f"  Found {bucket_count} anomaly point(s) in {bucket}.")

    return anomalies


def delete_anomalies(
    *,
    influx_url: str,
    influx_token: str,
    influx_org: str,
    anomalies: list[Anomaly],
) -> None:
    """Delete each recorded anomaly point from its bucket."""
    with influxdb_client.InfluxDBClient(
        url=influx_url, token=influx_token, org=influx_org
    ) as client:
        delete_api = client.delete_api()

        for idx, anomaly in enumerate(anomalies, 1):
            start_time = anomaly.time
            stop_time = start_time + timedelta(microseconds=1)
            tag_predicates = [f'{k}="{v}"' for k, v in sorted(anomaly.tags.items())]
            predicate = f'_measurement="{anomaly.measurement}"'
            if tag_predicates:
                predicate += " AND " + " AND ".join(tag_predicates)

            print(
                f"  ({idx}/{len(anomalies)}) Deleting from '{anomaly.bucket}' "
                f"@ {start_time.isoformat()}: {predicate}"
            )
            delete_api.delete(
                start=start_time,
                stop=stop_time,
                predicate=predicate,
                bucket=anomaly.bucket,
                org=influx_org,
            )


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Scan InfluxDB 2 collectd buckets for spike anomalies and optionally delete them."
    )
    parser.add_argument(
        "--url",
        default=config.INFLUX_URL,
        help=f"InfluxDB URL (default: {config.INFLUX_URL})",
    )
    parser.add_argument(
        "--org",
        default=config.INFLUX_ORG,
        help=f"InfluxDB organization (default: {config.INFLUX_ORG})",
    )
    parser.add_argument(
        "--token",
        default=config.INFLUX_TOKEN,
        help="InfluxDB API token (default: loaded from .env / config.py)",
    )
    parser.add_argument(
        "--start",
        default="-100y",
        help="Flux range start (default: -100y; e.g. --start=-30d, --start 30d, or 2026-01-01T00:00:00Z)",
    )
    parser.add_argument(
        "--link-speed-mbps",
        type=float,
        default=config.LINK_SPEED_MBPS,
        help=f"Link speed in Mb/s used to calculate the byte/s threshold (default: {config.LINK_SPEED_MBPS})",
    )
    parser.add_argument(
        "--margin-percent",
        type=float,
        default=config.ERROR_MARGIN_PERCENT,
        help=f"Safety margin percent above link speed (default: {config.ERROR_MARGIN_PERCENT})",
    )
    parser.add_argument(
        "--max-wifi-percent",
        type=float,
        default=config.MAX_WIFI_PERCENT,
        help=f"Max valid Wi-Fi radio utilization percent (default: {config.MAX_WIFI_PERCENT})",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="List anomalies only; do not ask to delete anything.",
    )
    parser.add_argument(
        "-y",
        "--yes",
        action="store_true",
        help="Delete all found anomalies without interactive confirmation.",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if re.fullmatch(r"\d+[a-zA-Z]+", args.start):
        args.start = f"-{args.start}"
    max_rate_bytes = _compute_max_rate_bytes_per_sec(
        args.link_speed_mbps, args.margin_percent
    )
    effective_mbps = max_rate_bytes * 8.0 / 1_000_000.0

    print("--- Anomaly Detector Configuration ---")
    print(f"InfluxDB URL       : {args.url}")
    print(f"InfluxDB Org       : {args.org}")
    print(f"Range start        : {args.start}")
    print(f"Buckets            : {', '.join(config.BUCKETS_TO_CHECK)}")
    print(
        f"Traffic threshold  : {max_rate_bytes:,.2f} B/s "
        f"({effective_mbps:,.2f} Mbps = {args.link_speed_mbps:g} Mbps + {args.margin_percent:g}%)"
    )
    print(f"Wi-Fi threshold    : {args.max_wifi_percent:g}%")
    print("--------------------------------------")

    try:
        anomalies = scan_anomalies(
            influx_url=args.url,
            influx_token=args.token,
            influx_org=args.org,
            buckets=config.BUCKETS_TO_CHECK,
            start=args.start,
            max_rate_bps_bytes=max_rate_bytes,
            max_wifi_percent=args.max_wifi_percent,
        )
    except (ApiException, OSError, ValueError) as exc:
        print(f"\nERROR during scan: {exc}", file=sys.stderr)
        return 1

    if not anomalies:
        print("\nScan complete. No anomalies found.")
        return 0

    print(f"\nScan complete. Total anomalies found: {len(anomalies)}")

    if args.dry_run:
        print("Dry-run mode enabled. No data was deleted.")
        return 0

    if not args.yes:
        try:
            confirm = input(
                f"Delete all {len(anomalies)} anomaly point(s)? Type 'DELETE' to confirm: "
            ).strip()
        except KeyboardInterrupt:
            print("\nCancelled by user.")
            return 0
        if confirm != "DELETE":
            print("Cancelled. No data was deleted.")
            return 0

    print("\nStarting deletion...")
    try:
        delete_anomalies(
            influx_url=args.url,
            influx_token=args.token,
            influx_org=args.org,
            anomalies=anomalies,
        )
    except (ApiException, OSError, ValueError) as exc:
        print(f"\nERROR during deletion: {exc}", file=sys.stderr)
        return 1

    print("\nDeletion complete.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
