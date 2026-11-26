# Projekt: collectd2grafana

## Środowisko uruchomieniowe (Docker Compose)
- InfluxDB 2: `http://localhost:8087` (kontener `influxdb`, org: `my-org`, bucket: `my-bucket`, profil CLI: `collectd2grafana-dev`).
- Grafana: `http://localhost:3001` (kontener `grafana`, dashboardy ładowane przez provisioning z `./grafana/dashboards`).
- Telegraf: odbiera metryki collectd na `25827/udp` (konfiguracja w `./telegraf/telegraf.conf`).

## Zasady pracy dla agenta
1. **Git:** Pracujemy na branchu developerskim. Nigdy nie dodawaj do Git katalogów `influxdb/data/`, `grafana/data/` ani `.venv/`.
2. **Grafana (Dashboardy jako kod):**
   - Jedynym źródłem prawdy dla dashboardów są pliki JSON w `./grafana/dashboards/`.
   - Nigdy nie próbuj zapisywać dashboardów przez API Grafany — edytuj pliki JSON bezpośrednio w repozytorium.
   - W zapytaniach Flux dla Grafany zawsze stosuj makra `v.timeRangeStart`, `v.timeRangeStop` oraz `v.windowPeriod`.
   - Serwer MCP `grafana` służy wyłącznie do inspekcji i weryfikacji działania (read-only).
3. **InfluxDB / Flux / Taski:**
   - Przed wdrożeniem taska lub zapytania przetestuj plik lokalnie poleceniem `influx query --file <plik.flux>`.
   - W skryptach tasków pilnuj poprawnego nagłówka `option task = { ... }`.
4. **Python i Shell:**
   - Do skryptów Pythona i analiz danych używaj `uv` (`uv run ...`) i zachowuj type hints oraz zgodność z `ruff`.
   - Skrypty bash zaczynaj od `#!/usr/bin/env bash` oraz `set -euo pipefail`.
