#!/usr/bin/env bash
set -euo pipefail

MARKER="/var/lib/influxdb2/.template_applied"
TEMPLATE="/docker-entrypoint-initdb.d/template.yml"

if [[ -f "${MARKER}" ]]; then
  echo "Template already applied, skipping."
  exit 0
fi

echo "Waiting for InfluxDB API to become ready..."
for _ in $(seq 1 60); do
  if influx ping >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

if ! influx ping >/dev/null 2>&1; then
  echo "ERROR: InfluxDB did not become ready within 60 seconds." >&2
  exit 1
fi

echo "Applying InfluxDB buckets and downsampling tasks template..."
influx apply \
  --org "${DOCKER_INFLUXDB_INIT_ORG}" \
  --token "${DOCKER_INFLUXDB_INIT_ADMIN_TOKEN}" \
  --file "${TEMPLATE}" \
  --force yes

touch "${MARKER}"
echo "Template applied successfully."
