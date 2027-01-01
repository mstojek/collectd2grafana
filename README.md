# collectd2grafana

A self-hosted Docker Compose monitoring stack for **any system running `collectd`** (Linux servers, Debian/Ubuntu, Raspberry Pi, BSD, NAS appliances, and OpenWrt routers) using **collectd → Telegraf → InfluxDB 2 → Grafana**, with automatic multi-tier downsampling (from real-time up to 100+ years) and pre-provisioned Grafana dashboards.

## Architecture

```text
Any Linux / BSD / NAS / OpenWrt host (collectd)
   │  UDP :25827 (collectd binary protocol)
   ▼
Telegraf
   │  InfluxDB v2 write API → bucket: collectd/autogen (raw bytes / values)
   ▼
InfluxDB 2
   │  6 scheduled Flux downsampling tasks
   │  autogen → day → week → month → year → tenyear → hundyear
   ▼
Grafana (auto-provisioned Flux datasource + 8 ready-to-use dashboards)
```

### Design highlights

- **Works with any `collectd` host:** Collects standard system and network metrics (`cpu`, `memory`, `load`, `uptime`, `interface`, `disk`, `df`, `thermal`, `ping`, `conntrack`, `dns`, `iptables`, etc.) from any Linux/BSD/OpenWrt machine, plus optional OpenWrt Wi-Fi (`iwinfo`) dashboards.
- **Zero-touch initialization:** On first boot, InfluxDB automatically creates all 8 `collectd/*` buckets and 6 Flux downsampling tasks from `influxdb/docker-entrypoint/template.yml`, while Grafana auto-provisions the `InfluxDB-Flux` datasource and all dashboards.
- **Consistent base units:** All InfluxDB buckets store raw units (**bytes**, **bytes/s**, **packets/s**, **queries/s**). Conversion to bits per second (`* 8`, `bps`) happens strictly in Grafana presentation queries.
- **Aggregated statistics:** Every downsampled bucket stores `mean`, `min`, `max` for gauges and `increase`, `mean_rate`, `min_rate`, `max_rate` for cumulative counters (`if_octets`, `ipt_bytes`, `if_packets`, `ipt_packets`, `disk_octets`, `dns_*`, etc.).
- **Dashboards as code (no conversion script needed):** Drop any exported Classic JSON dashboard straight into `grafana/dashboards/` and Grafana reloads it automatically.

## Repository Structure

```text
.
├── docker-compose.yml                         # InfluxDB 2 + Telegraf + Grafana stack
├── .env.example                               # Configuration template (copy to .env)
├── telegraf/
│   ├── telegraf.conf                          # UDP collectd listener → InfluxDB v2
│   └── types.db                               # collectd metric types (with OpenWrt extensions)
├── influxdb/
│   ├── types.db                               # Reference copy of collectd types.db
│   ├── docker-entrypoint/
│   │   ├── init-template.sh                   # Applies template.yml once on first boot
│   │   └── template.yml                       # Buckets + downsampling tasks template
│   └── tasks/                                 # Standalone Flux sources for each task
├── grafana/
│   ├── provisioning/
│   │   ├── datasources/default.yaml           # Flux datasource (reads env vars from .env)
│   │   └── dashboards/dashboards.yaml         # File provider for grafana/dashboards/
│   └── dashboards/                            # 8 pre-built JSON dashboards
└── scripts/
    ├── backup_influxdb.sh                     # Easy InfluxDB 2 backup (raw or .tar.gz)
    ├── restore_influxdb.sh                    # Easy restore from any path/archive + bucket conflict handler
    └── list_and_delete_anomalies/             # Detect & remove anomalous spike samples
        ├── list_anomalies.py
        ├── config.py
        └── requirements.txt
```

## Quick Start

### Prerequisites

- Docker Engine and Docker Compose v2 (`docker compose`)
- One or more hosts running `collectd` with the `network` plugin enabled

### 1. Clone and configure `.env`

```bash
git clone <your-repo-url> collectd2grafana
cd collectd2grafana
cp .env.example .env
nano .env
```

At minimum, replace the **3 secret placeholders** marked `changeme-*`. All other values have sensible defaults and only need to be edited if you want custom usernames, ports, or anonymous viewing.

#### Required settings (change before first start)

| Variable | Example / Default | What it does |
| --- | --- | --- |
| `INFLUXDB_PASSWORD` | `changeme-influxdb-password` | Password for the InfluxDB 2 admin account (`INFLUXDB_USERNAME`). **Must be at least 8 characters** (enforced by InfluxDB 2). |
| `INFLUXDB_ADMIN_TOKEN` | `changeme-super-secret-admin-token` | API token used internally by Telegraf, Grafana, the initialization template, and the backup/restore scripts. Generate a strong random token, e.g. with `openssl rand -hex 32`. |
| `GRAFANA_ADMIN_PASSWORD` | `changeme-grafana-password` | Password for logging into the Grafana web UI (`GRAFANA_ADMIN_USER`). |

#### Optional settings (safe to keep as defaults)

| Variable | Default | What it does |
| --- | --- | --- |
| `INFLUXDB_USERNAME` | `admin` | Username for the InfluxDB 2 web UI and CLI. |
| `INFLUXDB_ORG` | `collectd` | InfluxDB 2 organization name. Automatically shared with Telegraf, Grafana, and the helper scripts. |
| `INFLUXDB_BUCKET` | `default` | Initial bucket required by InfluxDB 2 during first-time setup. **Do not rename this to `collectd/autogen`** — all `collectd/*` buckets (`autogen`, `day`, `week`, `month`, `year`, `tenyear`, `hundyear`, `forever`) are created automatically by `template.yml`. |
| `INFLUXDB_RETENTION` | `1w` | Retention period of the initial `INFLUXDB_BUCKET` only (does **not** affect the `collectd/*` buckets, whose retentions are defined in `template.yml`). |
| `GRAFANA_ADMIN_USER` | `admin` | Username for logging into Grafana. |
| `GRAFANA_ANONYMOUS_ENABLED` | `false` | Set to `true` if you want anyone on your LAN to view dashboards without logging in. Keep `false` on untrusted networks. |
| `GRAFANA_ANONYMOUS_ROLE` | `Viewer` | Permission level for anonymous users when `GRAFANA_ANONYMOUS_ENABLED=true` (`Viewer` = read-only). |

#### Host ports & multi-instance settings (change only if ports are already in use)

| Variable | Default | What it does |
| --- | --- | --- |
| `GRAFANA_PORT` | `3001` | Host TCP port for the Grafana web UI (`http://<host-ip>:<GRAFANA_PORT>`). |
| `INFLUXDB_PORT` | `8087` | Host TCP port for the InfluxDB 2 web UI and API (`http://<host-ip>:<INFLUXDB_PORT>`). |
| `COLLECTD_PORT` | `25827` | Host **UDP** port where Telegraf listens for incoming `collectd` packets. If you change this, configure the exact same port in your `collectd` clients. |
| `COMPOSE_PROJECT_NAME` | *(commented out)* | Optional Docker Compose project prefix. Leave commented out for a single instance; uncomment and set a unique name (e.g. `collectd-test`) when running multiple instances on the same machine. |

> **Important notes:**
> - `.env` is listed in `.gitignore` — never commit your real passwords or tokens to Git.
> - `INFLUXDB_*` and `GRAFANA_ADMIN_*` credentials are applied **only on first initialization** (when `influxdb/data/` and the `grafana-data` volume are empty). Changing passwords in `.env` later will not overwrite an already-initialized database — change them in the InfluxDB/Grafana UI or reset the volumes if starting fresh.
> - Quick way to generate a secure `INFLUXDB_ADMIN_TOKEN`:
>   ```bash
>   openssl rand -hex 32
>   ```

### 2. Start the stack

```bash
docker compose up -d
```

Verify that all containers are running and the InfluxDB template was applied on first boot:

```bash
docker compose ps
docker compose logs influxdb
```

### 3. Access the services

| Service | Default URL | Notes |
| --- | --- | --- |
| **Grafana** | `http://localhost:3001` | Login with `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD`; dashboards are under **Dashboards → Collectd2Grafana** |
| **InfluxDB 2** | `http://localhost:8087` | Login with `INFLUXDB_USERNAME` / `INFLUXDB_PASSWORD` |
| **Telegraf (collectd)** | `udp://<docker-host-ip>:25827` | Target address for all `collectd` clients |

## Configuring `collectd` Clients

You can send metrics from **any** machine running `collectd` — one host or many hosts simultaneously (each host appears automatically in the Grafana `$hostname` dropdown).

### Option A: Linux (Debian / Ubuntu / Raspberry Pi OS / Arch / etc.)

Install `collectd`:

```bash
sudo apt update && sudo apt install -y collectd
```

Edit `/etc/collectd/collectd.conf` (or create `/etc/collectd/collectd.conf.d/network.conf`) to load the plugins you want and forward metrics to your Docker host's IP and `COLLECTD_PORT` (`25827` by default):

```apache
Hostname "my-linux-server"
Interval 10

LoadPlugin cpu
LoadPlugin memory
LoadPlugin load
LoadPlugin uptime
LoadPlugin interface
LoadPlugin disk
LoadPlugin df
LoadPlugin thermal
LoadPlugin ping
LoadPlugin network

<Plugin network>
    Server "<docker-host-ip>" "25827"
</Plugin>
```

Restart `collectd`:

```bash
sudo systemctl enable --now collectd
sudo systemctl restart collectd
```

### Option B: OpenWrt Router

Install `collectd` and the desired plugins (via `opkg` or `apk` depending on your OpenWrt version):

- Core & sender: `collectd`, `collectd-mod-network`
- System & network: `collectd-mod-cpu`, `collectd-mod-memory`, `collectd-mod-load`, `collectd-mod-uptime`, `collectd-mod-interface`, `collectd-mod-conntrack`, `collectd-mod-ping`, `collectd-mod-thermal`
- Wi-Fi & DNS (optional): `collectd-mod-iwinfo`, `collectd-mod-dns`
- Per-client traffic accounting (optional): `collectd-mod-iptables` (e.g. with `nlbwmon` / `iptmon` rules)

In LuCI (**Statistics → Setup → Output plugins → Network**) or `/etc/config/luci_statistics`, set the server to `<docker-host-ip>` and port `25827`, then restart `luci_statistics` / `collectd`.

> **Custom `types.db`:** Both `telegraf/types.db` (mounted by Telegraf) and `influxdb/types.db` include standard `collectd` types plus OpenWrt extensions (such as `stations`). If you enable custom collectd plugins on your hosts, add their definitions to `telegraf/types.db` (and keep `influxdb/types.db` in sync) and restart Telegraf (`docker compose restart telegraf`).

## Buckets & Downsampling Cascade

All buckets and tasks are provisioned automatically from `influxdb/docker-entrypoint/template.yml` (individual Flux sources live in `influxdb/tasks/` for readability and standalone testing).

| Bucket | Retention | Downsampling Task | Schedule / Offset | Source Bucket |
| --- | --- | --- | --- | --- |
| `collectd/autogen` | 24h (`86400s`) | — (raw Telegraf writes) | continuous | Telegraf UDP |
| `collectd/day` | 25h (`90000s`) | `1. collectd_downsample_day_from_autogen` | every `1m` / offset `1m` | `collectd/autogen` |
| `collectd/week` | 8d (`691200s`) | `2. collectd_downsample_week_from_day` | every `5m` / offset `2m` | `collectd/day` |
| `collectd/month` | 32d (`2764800s`) | `3. collectd_downsample_month_from_week` | every `30m` / offset `3m` | `collectd/week` |
| `collectd/year` | ~370d (`31996800s`) | `4. collectd_downsample_year_from_month` | every `6h` / offset `4m` | `collectd/month` |
| `collectd/tenyear` | ~10.1y (`319996800s`) | `5. collectd_downsample_tenyear_from_year` | every `1d` / offset `5m` | `collectd/year` |
| `collectd/hundyear` | ~101.5y (`3199996800s`) | `6. collectd_downsample_hundyear_from_tenyear` | every `1w` / offset `6m` | `collectd/tenyear` |
| `collectd/forever` | infinite | — (reserved for custom long-term archives) | — | — |

### Optional counter spike guard

Task 1 (`01_downsample_day_from_autogen.flux`) uses `derivative(..., nonNegative: true, initialZero: false)` over a `65s` lookback window so host reboots or counter resets do not create false spikes.

If firewall/iptables counters occasionally glitch above your physical link speed, you can optionally set `maxBytesPerSec` at the top of Task 1 (default `0.0` = disabled; e.g. `125000000.0` for a 1 Gbps cap = 125 MB/s).

## Grafana Dashboards

All dashboards in `grafana/dashboards/` are auto-provisioned into the **Collectd2Grafana** folder (reloaded every 10 seconds):

| # | Dashboard File | Bucket(s) Used | Purpose |
| --- | --- | --- | --- |
| 1 | `System_Hardware-Aggregated.json` | `collectd/day` … `collectd/hundyear` | Universal Linux / RPi / server metrics: Uptime, CPU, RAM, Load, Disk Space (`df`), Disk I/O, Temperatures, S.M.A.R.T., Network TX/RX, Ping + optional Packets/IOPS |
| 2 | `Main_metrics-Aggregated.json` | `collectd/day` … `collectd/hundyear` | Router / gateway historical metrics: CPU, RAM, Load, Interfaces TX/RX, Client Traffic Downlink (TX) / Uplink (RX), Wi-Fi, Conntrack, DNS, DHCP + optional Packets & Drops |
| 3 | `WifiRadio-Aggregated.json` | `collectd/day` … `collectd/hundyear` | Historical Wi-Fi radio traffic, bitrates, RSSI, utilization, collisions + optional Wi-Fi Packets & Drops |
| 4 | `WifiRadio-per_station-Aggregated.json` | `collectd/day` … `collectd/hundyear` | Historical per-client Wi-Fi station diagnostics (Downlink/Uplink Data Rate & RSSI) |
| 5 | `System_Hardware-RealTime.json` | `collectd/autogen` | High-resolution real-time OS & hardware metrics |
| 6 | `Main_Metrics-RealTime.json` | `collectd/autogen` | High-resolution real-time router & network metrics |
| 7 | `WifiRadio-RealTime.json` | `collectd/autogen` | High-resolution real-time Wi-Fi radio metrics |
| 8 | `WifiRadio-per_station-RealTime.json` | `collectd/autogen` | High-resolution real-time per-client Wi-Fi diagnostics |

> **Collapsed optional rows:** Packet-rate, error/drop, and disk IOPS panels are placed inside collapsed rows (`collapsed: true`) so they generate **zero** InfluxDB query load until you expand them.

### Adding or editing dashboards (no conversion script required!)

Because the provisioned datasource in `grafana/provisioning/datasources/default.yaml` has a fixed `uid: InfluxDB-Flux` and `isDefault: true`, **you do not need any external conversion script**:

1. Create or edit a dashboard in the Grafana UI (using the `InfluxDB-Flux` datasource).
2. Click **Export → Export as JSON**.
3. Choose **Classic** format and make sure **Export for sharing externally** is turned **OFF**.
   - Keeping *Export for sharing externally* **OFF** preserves the exact `{"type": "influxdb", "uid": "InfluxDB-Flux"}` datasource reference instead of replacing it with `${DS_INFLUXDB-FLUX}`.
4. Save the downloaded `.json` file directly into `grafana/dashboards/`.
5. Wait up to 10 seconds (or refresh Grafana) — the dashboard appears automatically!

> **Tip for dashboards downloaded from Grafana.com:** External dashboards shared on Grafana.com often contain placeholder UIDs like `"${DS_INFLUXDB-FLUX}"`. Simply replace that placeholder string with `"InfluxDB-Flux"` (or import it once through the Grafana UI, bind it to `InfluxDB-Flux`, and re-export with **Export for sharing externally = OFF**).

## Backup & Restore (InfluxDB 2)

Two helper scripts in `scripts/` handle backups and restores automatically using your `.env` credentials (no manual copying into container folders or manual bucket deletion required).

### Creating a backup

```bash
# Uncompressed backup of your organization into ./backup/YYYY-MM-DD_HH-MM-SS
./scripts/backup_influxdb.sh

# Compressed single-file archive (./backup/YYYY-MM-DD_HH-MM-SS.tar.gz)
./scripts/backup_influxdb.sh --compress

# Custom name + full InfluxDB instance backup (includes metadata, tasks, tokens)
./scripts/backup_influxdb.sh --full --compress --name before-migration

# Automated daily backup with 14-day retention (great for cron)
./scripts/backup_influxdb.sh --compress --keep-days 14
```

Example `crontab -e` entry (daily compressed backup at 03:15, keeping 14 days):

```cron
15 3 * * * /path/to/collectd2grafana/scripts/backup_influxdb.sh --compress --keep-days 14 >> /var/log/influx_backup.log 2>&1
```

### Restoring a backup

Pass **any** local directory or `.tar.gz` / `.tgz` archive path on your host — the script automatically stages/extracts it into `./backup/` for the container and cleans up temporary files afterward:

```bash
# Restore from a directory inside ./backup/
./scripts/restore_influxdb.sh ./backup/2026-12-30_03-15-00

# Restore directly from a compressed archive anywhere on disk
./scripts/restore_influxdb.sh ~/Downloads/2026-12-30_03-15-00.tar.gz

# List available backups in ./backup/
./scripts/restore_influxdb.sh
```

#### Handling existing buckets automatically

On a fresh stack, `init-template.sh` creates empty `collectd/*` buckets, and `influx restore` refuses to overwrite buckets with the same name. `restore_influxdb.sh` handles this safely:

- It inspects the backup's `*.manifest` and compares it with existing buckets in InfluxDB.
- When conflicts are detected, it displays a **clear warning listing the exact buckets that will be permanently erased** and asks you to type `DELETE` to confirm before deleting them and restoring the backup.
- You can also pass `--delete-existing-buckets` explicitly (or `--full` when restoring a full instance backup created with `backup_influxdb.sh --full`).

## Detecting & Removing Data Anomalies

Occasionally a router reboot or `iptables` counter reset can record a single impossible spike (e.g. 5 Gbps on a 100 Mbps link) or Wi-Fi utilization above 100%. Use `scripts/list_and_delete_anomalies/list_anomalies.py` to scan all aggregated buckets and selectively delete only those points.

Connection details (`INFLUX_URL`, `INFLUX_TOKEN`, `INFLUX_ORG`) are loaded automatically from `.env`. Edit `scripts/list_and_delete_anomalies/config.py` (or pass CLI flags) to set your link speed in **Mb/s** — the script automatically converts it to **bytes/s** to match InfluxDB storage units.

### Running with `uv` (recommended, zero setup)

```bash
# Safe dry-run scan (lists anomalies without deleting anything)
uv run scripts/list_and_delete_anomalies/list_anomalies.py --link-speed-mbps 100 --dry-run

# Interactive scan and deletion (asks for 'DELETE' confirmation)
uv run scripts/list_and_delete_anomalies/list_anomalies.py --link-speed-mbps 100
```

### Running with standard Python (`venv` + `pip`)

```bash
python3 -m venv .venv-anomalies
source .venv-anomalies/bin/activate
pip install -r scripts/list_and_delete_anomalies/requirements.txt
python3 scripts/list_and_delete_anomalies/list_anomalies.py --link-speed-mbps 100 --dry-run
```

## Running Multiple Instances on the Same Host

You can run two or more completely isolated instances of this stack on the same machine (for example `prod` and `test`), each in its own directory:

1. Clone the repository into a separate directory (e.g. `/opt/collectd2grafana-test`).
2. Copy `.env.example` to `.env` and assign **unique host ports** and a **unique `COMPOSE_PROJECT_NAME`**:
   ```env
   COMPOSE_PROJECT_NAME=collectd-test
   INFLUXDB_PORT=8088
   GRAFANA_PORT=3002
   COLLECTD_PORT=25828
   ```
3. Start the second stack with `docker compose up -d`.

Docker Compose isolates each instance's containers, internal network, and `grafana-data` volume automatically, and `./scripts/backup_influxdb.sh` / `./scripts/restore_influxdb.sh` always target the `influxdb` container belonging to the directory from which you run them.

## Deploying on Another Computer

1. Install Docker and Docker Compose on the new host.
2. Clone the repository and configure `.env`:
   ```bash
   git clone <your-repo-url> collectd2grafana
   cd collectd2grafana
   cp .env.example .env
   nano .env
   ```
3. Start the stack:
   ```bash
   docker compose up -d
   ```
4. *(Optional)* Migrate historical data from your previous server:
   - On the old server: `./scripts/backup_influxdb.sh --compress`
   - Copy the `.tar.gz` file to the new server (e.g. via `scp`).
   - On the new server: `./scripts/restore_influxdb.sh /path/to/backup.tar.gz` (confirm deletion of the empty initial buckets by typing `DELETE`).
5. Point your `collectd` clients to the new host's IP on port `25827/udp`.

## License

This project is licensed under the GNU General Public License v3.0 — see [LICENSE](LICENSE) for details.
