"""Configuration for the InfluxDB anomaly detection & cleanup script.

Connection settings (INFLUX_URL, INFLUX_TOKEN, INFLUX_ORG) are loaded
automatically from the repository's `.env` file (or environment variables),
so you normally only need to adjust LINK_SPEED_MBPS and optional filters below.
"""

from __future__ import annotations

import os
from pathlib import Path


def _load_dotenv(env_path: Path) -> dict[str, str]:
    """Parse simple KEY=VALUE pairs from a .env file without extra dependencies."""
    values: dict[str, str] = {}
    if not env_path.is_file():
        return values
    for raw_line in env_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        values[key.strip()] = value.strip().strip('"').strip("'")
    return values


_REPO_ROOT = Path(__file__).resolve().parents[2]
_DOTENV = _load_dotenv(_REPO_ROOT / ".env")


def _get_env(name: str, default: str) -> str:
    return os.environ.get(name) or _DOTENV.get(name) or default


# ---------------------------------------------------------------------------
# InfluxDB 2 connection (loaded automatically from .env / environment)
# ---------------------------------------------------------------------------
_INFLUX_PORT = _get_env("INFLUXDB_PORT", "8087")
INFLUX_URL: str = _get_env("INFLUX_URL", f"http://localhost:{_INFLUX_PORT}")
INFLUX_TOKEN: str = _get_env(
    "INFLUXDB_ADMIN_TOKEN", "changeme-super-secret-admin-token"
)
INFLUX_ORG: str = _get_env("INFLUXDB_ORG", "collectd")

# ---------------------------------------------------------------------------
# Buckets to scan
# ---------------------------------------------------------------------------
BUCKETS_TO_CHECK: list[str] = [
    "collectd/day",
    "collectd/week",
    "collectd/month",
    "collectd/year",
    "collectd/tenyear",
    "collectd/hundyear",
]

# ---------------------------------------------------------------------------
# Network traffic anomaly detection (iptables / interface byte-rate counters)
# ---------------------------------------------------------------------------
# Note: All collectd/* buckets store counter rates in BYTES per second (B/s).
# Set your physical link speed below in Mb/s (Mbps); the script automatically
# converts it to bytes/s (1 Mb/s = 1,000,000 bits/s = 125,000 bytes/s).
LINK_SPEED_MBPS: float = 100.0
ERROR_MARGIN_PERCENT: float = 60.0

MAX_RATE_BYTES_PER_SEC: float = (LINK_SPEED_MBPS * 1_000_000.0 / 8.0) * (
    1.0 + ERROR_MARGIN_PERCENT / 100.0
)

# Empty list = check ALL hosts. Restrict to specific hosts if desired, e.g. ["router-1"].
HOSTS_TO_CHECK: list[str] = []

# iptables chain instances to check (leave empty to check all iptables_value instances).
INSTANCES_TO_CHECK: list[str] = [
    "mangle-iptmon_tx",
    "mangle-iptmon_rx",
    "mangle-nlbwmon_tx",
    "mangle-nlbwmon_rx",
]

# ---------------------------------------------------------------------------
# Wi-Fi radio utilization anomaly detection (optional, for OpenWrt iwinfo)
# ---------------------------------------------------------------------------
MAX_WIFI_PERCENT: float = 120.0

# Empty list = check ALL hosts / Wi-Fi interfaces.
WIFI_HOSTS_TO_CHECK: list[str] = []
WIFI_INSTANCES_TO_CHECK: list[str] = []

WIFI_TYPE_INSTANCES_TO_CHECK: list[str] = [
    "transmit",
    "busy",
    "bss_receive",
]
