#!/usr/bin/env bash
set -euo pipefail

# Backup InfluxDB 2 data from the Docker container into ./backup/.
# Reads credentials from the repository's .env file automatically.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${REPO_ROOT}/.env"
BACKUP_ROOT="${REPO_ROOT}/backup"

CONTAINER_NAME="${INFLUXDB_CONTAINER:-}"
BACKUP_NAME="$(date '+%Y-%m-%d_%H-%M-%S')"
COMPRESS=false
FULL_BACKUP=false
KEEP_DAYS=""

usage() {
  cat <<'EOF'
Usage: ./scripts/backup_influxdb.sh [OPTIONS]

Create an InfluxDB 2 backup inside ./backup/ using credentials from .env.

Options:
  -n, --name NAME        Custom backup name (default: YYYY-MM-DD_HH-MM-SS)
  -c, --compress         Archive backup directory into <name>.tar.gz and remove raw folder
      --full             Back up the entire InfluxDB instance (metadata, tokens, tasks,
                         all orgs & buckets) instead of only INFLUXDB_ORG
      --keep-days N      Delete backup files/folders in ./backup/ older than N days
      --container NAME   Override InfluxDB Docker container name/ID
                         (default: auto-detected from this directory's docker compose stack)
  -h, --help             Show this help message

Examples:
  ./scripts/backup_influxdb.sh
  ./scripts/backup_influxdb.sh --compress
  ./scripts/backup_influxdb.sh --full --compress --name before-upgrade
  ./scripts/backup_influxdb.sh --compress --keep-days 14
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--name)
      [[ $# -ge 2 ]] || { echo "ERROR: --name requires a value." >&2; exit 1; }
      BACKUP_NAME="$2"
      shift 2
      ;;
    -c|--compress)
      COMPRESS=true
      shift
      ;;
    --full)
      FULL_BACKUP=true
      shift
      ;;
    --keep-days)
      [[ $# -ge 2 ]] || { echo "ERROR: --keep-days requires a positive integer." >&2; exit 1; }
      KEEP_DAYS="$2"
      shift 2
      ;;
    --container)
      [[ $# -ge 2 ]] || { echo "ERROR: --container requires a value." >&2; exit 1; }
      CONTAINER_NAME="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "${BACKUP_NAME}" == */* || "${BACKUP_NAME}" == ".." || "${BACKUP_NAME}" == "." || -z "${BACKUP_NAME}" ]]; then
  echo "ERROR: Invalid backup name '${BACKUP_NAME}'. Use a simple directory name without '/'." >&2
  exit 1
fi

if [[ -n "${KEEP_DAYS}" && ! "${KEEP_DAYS}" =~ ^[0-9]+$ ]]; then
  echo "ERROR: --keep-days must be a non-negative integer, got '${KEEP_DAYS}'." >&2
  exit 1
fi

# Load .env if present (without overriding already-exported env vars)
if [[ -f "${ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
fi

INFLUXDB_ORG="${INFLUXDB_ORG:-collectd}"
INFLUXDB_ADMIN_TOKEN="${INFLUXDB_ADMIN_TOKEN:-}"

if [[ -z "${INFLUXDB_ADMIN_TOKEN}" ]]; then
  echo "ERROR: INFLUXDB_ADMIN_TOKEN is not set. Create .env from .env.example or export INFLUXDB_ADMIN_TOKEN." >&2
  exit 1
fi

# Pick docker or sudo docker automatically
if [[ -n "${DOCKER_CMD:-}" ]]; then
  read -r -a DOCKER <<< "${DOCKER_CMD}"
elif docker info >/dev/null 2>&1; then
  DOCKER=(docker)
elif sudo -n docker info >/dev/null 2>&1 || command -v sudo >/dev/null 2>&1; then
  DOCKER=(sudo docker)
else
  echo "ERROR: Cannot talk to Docker daemon. Add your user to the 'docker' group or run with sudo." >&2
  exit 1
fi

if [[ -z "${CONTAINER_NAME}" ]]; then
  CONTAINER_NAME="$("${DOCKER[@]}" compose --project-directory "${REPO_ROOT}" ps -q influxdb 2>/dev/null | head -n 1 || true)"
  if [[ -z "${CONTAINER_NAME}" ]]; then
    echo "ERROR: No running 'influxdb' container found for stack in '${REPO_ROOT}'." >&2
    echo "       Start the stack with 'docker compose up -d' or pass --container NAME." >&2
    exit 1
  fi
fi

if ! "${DOCKER[@]}" inspect --format '{{.State.Running}}' "${CONTAINER_NAME}" 2>/dev/null | grep -q '^true$'; then
  echo "ERROR: Docker container '${CONTAINER_NAME}' is not running." >&2
  exit 1
fi

CONTAINER_LABEL="$("${DOCKER[@]}" inspect --format '{{.Name}}' "${CONTAINER_NAME}" 2>/dev/null | sed 's|^/||' || echo "${CONTAINER_NAME}")"
echo "Target container: ${CONTAINER_LABEL}"

mkdir -p "${BACKUP_ROOT}"

HOST_TARGET="${BACKUP_ROOT}/${BACKUP_NAME}"
CONTAINER_TARGET="/backup_in_container/${BACKUP_NAME}"

if [[ -e "${HOST_TARGET}" || ( "${COMPRESS}" == true && -e "${HOST_TARGET}.tar.gz" ) ]]; then
  echo "ERROR: Backup target already exists: ${HOST_TARGET}" >&2
  exit 1
fi

BACKUP_ARGS=(exec "${CONTAINER_NAME}" influx backup --token "${INFLUXDB_ADMIN_TOKEN}")
if [[ "${FULL_BACKUP}" == false ]]; then
  BACKUP_ARGS+=(--org "${INFLUXDB_ORG}")
  echo "Creating InfluxDB organization backup (org: ${INFLUXDB_ORG}) -> ${HOST_TARGET}"
else
  echo "Creating FULL InfluxDB instance backup -> ${HOST_TARGET}"
fi
BACKUP_ARGS+=("${CONTAINER_TARGET}")

"${DOCKER[@]}" "${BACKUP_ARGS[@]}"

FINAL_PATH="${HOST_TARGET}"
if [[ "${COMPRESS}" == true ]]; then
  ARCHIVE_PATH="${BACKUP_ROOT}/${BACKUP_NAME}.tar.gz"
  echo "Compressing backup -> ${ARCHIVE_PATH}"
  tar -czf "${ARCHIVE_PATH}" -C "${BACKUP_ROOT}" "${BACKUP_NAME}"
  rm -rf "${HOST_TARGET}"
  FINAL_PATH="${ARCHIVE_PATH}"
fi

if [[ -n "${KEEP_DAYS}" ]]; then
  echo "Cleaning up backups in ${BACKUP_ROOT} older than ${KEEP_DAYS} day(s)..."
  find "${BACKUP_ROOT}" -mindepth 1 -maxdepth 1 \
    ! -name '.restore_tmp_*' \
    -mtime "+${KEEP_DAYS}" \
    -exec rm -rf {} +
fi

echo ""
echo "Backup completed successfully:"
echo "  ${FINAL_PATH}"
echo ""
echo "To restore this backup later, run:"
if [[ "${FULL_BACKUP}" == true ]]; then
  echo "  ./scripts/restore_influxdb.sh --full \"${FINAL_PATH}\""
else
  echo "  ./scripts/restore_influxdb.sh \"${FINAL_PATH}\""
fi
