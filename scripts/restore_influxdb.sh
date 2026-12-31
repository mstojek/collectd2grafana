#!/usr/bin/env bash
set -euo pipefail

# Restore an InfluxDB 2 backup from any local directory or .tar.gz/.tgz archive.
# Automatically handles staging into ./backup/ (mounted in the container),
# detects conflicting buckets, and optionally deletes them after explicit confirmation.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${REPO_ROOT}/.env"
BACKUP_ROOT="${REPO_ROOT}/backup"

CONTAINER_NAME="${INFLUXDB_CONTAINER:-}"
BACKUP_SOURCE=""
DELETE_EXISTING_BUCKETS=false
FULL_RESTORE=false
ASSUME_YES=false
TARGET_ORG_OVERRIDE=""

TMP_STAGE_DIR=""

cleanup() {
  if [[ -n "${TMP_STAGE_DIR}" && -d "${TMP_STAGE_DIR}" ]]; then
    rm -rf "${TMP_STAGE_DIR}"
  fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: ./scripts/restore_influxdb.sh [OPTIONS] <backup-dir-or-archive>

Restore an InfluxDB 2 backup into the running Docker container.

<backup-dir-or-archive> can be ANY path on the host:
  - a directory inside ./backup/         (e.g. ./backup/2026-12-30)
  - a directory anywhere on disk         (e.g. /tmp/my-influx-backup)
  - a .tar.gz or .tgz backup archive     (e.g. ~/Downloads/influx_2026-12-30.tgz)

Options:
      --delete-existing-buckets   Delete conflicting buckets in InfluxDB before restoring
                                  (also offered interactively when conflicts are detected)
      --full                      Perform a FULL restore (`influx restore --full`),
                                  overwriting ALL metadata, users, tokens, tasks and data
      --org NAME                  Override destination organization (default: INFLUXDB_ORG from .env)
      --container NAME            Override InfluxDB Docker container name/ID
                                  (default: auto-detected from this directory's docker compose stack)
  -y, --yes                       Skip interactive confirmation prompts (use with caution!)
  -h, --help                      Show this help message

Examples:
  ./scripts/restore_influxdb.sh ./backup/2026-12-30_12-00-00
  ./scripts/restore_influxdb.sh ~/Downloads/influx_2026-12-30.tgz
  ./scripts/restore_influxdb.sh --delete-existing-buckets ./backup/2026-12-30.tar.gz
  ./scripts/restore_influxdb.sh --full ./backup/full_2026-12-30.tar.gz
EOF
}

list_available_backups() {
  if [[ -d "${BACKUP_ROOT}" ]]; then
    local found
    found="$(find "${BACKUP_ROOT}" -mindepth 1 -maxdepth 1 ! -name '.restore_tmp_*' | sort || true)"
    if [[ -n "${found}" ]]; then
      echo ""
      echo "Available backups in ${BACKUP_ROOT}:"
      while IFS= read -r item; do
        echo "  ${item}"
      done <<< "${found}"
    fi
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --delete-existing-buckets)
      DELETE_EXISTING_BUCKETS=true
      shift
      ;;
    --full)
      FULL_RESTORE=true
      shift
      ;;
    --org)
      [[ $# -ge 2 ]] || { echo "ERROR: --org requires a value." >&2; exit 1; }
      TARGET_ORG_OVERRIDE="$2"
      shift 2
      ;;
    --container)
      [[ $# -ge 2 ]] || { echo "ERROR: --container requires a value." >&2; exit 1; }
      CONTAINER_NAME="$2"
      shift 2
      ;;
    -y|--yes)
      ASSUME_YES=true
      shift
      ;;
    -h|--help)
      usage
      list_available_backups
      exit 0
      ;;
    -*)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      if [[ -n "${BACKUP_SOURCE}" ]]; then
        echo "ERROR: Unexpected extra argument: $1" >&2
        usage >&2
        exit 1
      fi
      BACKUP_SOURCE="$1"
      shift
      ;;
  esac
done

if [[ -z "${BACKUP_SOURCE}" ]]; then
  usage
  list_available_backups
  exit 1
fi

if [[ ! -e "${BACKUP_SOURCE}" ]]; then
  echo "ERROR: Backup path not found: ${BACKUP_SOURCE}" >&2
  list_available_backups
  exit 1
fi

# Load .env if present
if [[ -f "${ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
fi

INFLUXDB_ORG="${TARGET_ORG_OVERRIDE:-${INFLUXDB_ORG:-collectd}}"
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
BACKUP_ROOT_REAL="$(realpath "${BACKUP_ROOT}")"
SOURCE_REAL="$(realpath "${BACKUP_SOURCE}")"

# Stage backup inside ./backup/ so the container can see it at /backup_in_container/...
HOST_BACKUP_DIR=""
if [[ -f "${SOURCE_REAL}" ]]; then
  case "${SOURCE_REAL}" in
    *.tar.gz|*.tgz)
      TMP_STAGE_DIR="${BACKUP_ROOT_REAL}/.restore_tmp_$$"
      mkdir -p "${TMP_STAGE_DIR}"
      echo "Extracting archive '${BACKUP_SOURCE}' to temporary staging directory..."
      tar -xzf "${SOURCE_REAL}" -C "${TMP_STAGE_DIR}"
      HOST_BACKUP_DIR="${TMP_STAGE_DIR}"
      ;;
    *)
      echo "ERROR: Unsupported file format '${BACKUP_SOURCE}'. Provide a directory or .tar.gz/.tgz archive." >&2
      exit 1
      ;;
  esac
elif [[ -d "${SOURCE_REAL}" ]]; then
  if [[ "${SOURCE_REAL}" == "${BACKUP_ROOT_REAL}/"* ]]; then
    HOST_BACKUP_DIR="${SOURCE_REAL}"
  else
    TMP_STAGE_DIR="${BACKUP_ROOT_REAL}/.restore_tmp_$$"
    mkdir -p "${TMP_STAGE_DIR}"
    echo "Staging external backup directory '${BACKUP_SOURCE}' into ${BACKUP_ROOT}/..."
    cp -a "${SOURCE_REAL}/." "${TMP_STAGE_DIR}/"
    HOST_BACKUP_DIR="${TMP_STAGE_DIR}"
  fi
else
  echo "ERROR: '${BACKUP_SOURCE}' is neither a regular file nor a directory." >&2
  exit 1
fi

# Locate the directory actually containing the InfluxDB *.manifest file
MANIFEST_FILE="$(find "${HOST_BACKUP_DIR}" -maxdepth 3 -type f -name '*.manifest' | head -n 1 || true)"
if [[ -z "${MANIFEST_FILE}" ]]; then
  echo "ERROR: No InfluxDB '*.manifest' file found inside '${BACKUP_SOURCE}'." >&2
  echo "       Make sure this is a valid InfluxDB 2 backup created with 'influx backup'." >&2
  exit 1
fi

MANIFEST_DIR="$(dirname "${MANIFEST_FILE}")"
REL_PATH="${MANIFEST_DIR#"${BACKUP_ROOT_REAL}/"}"
CONTAINER_BACKUP_DIR="/backup_in_container/${REL_PATH}"

echo "Prepared backup directory in container: ${CONTAINER_BACKUP_DIR}"
echo "Manifest file: $(basename "${MANIFEST_FILE}")"

# Extract bucket names recorded in the manifest (if jq is available, fall back to grep/sed)
extract_manifest_buckets() {
  local manifest="$1"
  if command -v jq >/dev/null 2>&1; then
    jq -r '(.buckets // .files)[]?.bucketName // empty | select(startswith("_") | not)' "${manifest}" | sort -u
  else
    grep -oE '"bucketName"[[:space:]]*:[[:space:]]*"[^"]+"' "${manifest}" \
      | sed -E 's/.*"bucketName"[[:space:]]*:[[:space:]]*"([^"]+)"/\1/' \
      | grep -v '^_' \
      | sort -u
  fi
}

# Extract organization name recorded in the manifest (works with or without jq)
extract_manifest_org() {
  local manifest="$1"
  if command -v jq >/dev/null 2>&1; then
    jq -r '[(.buckets // .files)[]?.organizationName // empty] | unique | .[0] // empty' "${manifest}"
  else
    grep -oE '"organizationName"[[:space:]]*:[[:space:]]*"[^"]+"' "${manifest}" \
      | sed -E 's/.*"organizationName"[[:space:]]*:[[:space:]]*"([^"]+)"/\1/' \
      | sort -u \
      | head -n 1
  fi
}

# List existing non-system buckets in InfluxDB for the target organization
list_existing_buckets() {
  local raw
  if ! raw="$("${DOCKER[@]}" exec "${CONTAINER_NAME}" \
    influx bucket list --org "${INFLUXDB_ORG}" --token "${INFLUXDB_ADMIN_TOKEN}" --hide-headers)"; then
    echo "ERROR: Failed to list existing buckets in org '${INFLUXDB_ORG}'. Check INFLUXDB_ORG / INFLUXDB_ADMIN_TOKEN in .env." >&2
    return 1
  fi
  printf '%s\n' "${raw}" | awk 'NF >= 2 && $2 !~ /^_/ { print $2 }' | sort -u
}

if [[ "${FULL_RESTORE}" == true ]]; then
  echo ""
  echo "========================================================================"
  echo "WARNING: FULL INFLUXDB RESTORE (--full)"
  echo "========================================================================"
  echo "This will COMPLETELY OVERWRITE all existing InfluxDB metadata, users,"
  echo "tokens, organizations, tasks, and bucket data inside container '${CONTAINER_LABEL}'!"
  echo ""
  if [[ "${ASSUME_YES}" == false ]]; then
    read -r -p "Type 'RESTORE' to confirm full overwrite (anything else cancels): " confirm
    if [[ "${confirm}" != "RESTORE" ]]; then
      echo "Cancelled. No changes were made."
      exit 0
    fi
  fi

  echo "Running full restore..."
  "${DOCKER[@]}" exec "${CONTAINER_NAME}" \
    influx restore --full \
      --token "${INFLUXDB_ADMIN_TOKEN}" \
      "${CONTAINER_BACKUP_DIR}"

  echo ""
  echo "Full restore completed successfully."
  exit 0
fi

# Organization restore mode: detect source org and bucket name conflicts before restoring
SOURCE_ORG="$(extract_manifest_org "${MANIFEST_FILE}")"
mapfile -t MANIFEST_BUCKETS < <(extract_manifest_buckets "${MANIFEST_FILE}")
mapfile -t EXISTING_BUCKETS < <(list_existing_buckets)

echo "Backup organization: ${SOURCE_ORG:-<unknown>} -> Target organization: ${INFLUXDB_ORG}"
echo "Backup buckets (${#MANIFEST_BUCKETS[@]}): ${MANIFEST_BUCKETS[*]:-<none>}"
echo "Existing buckets in '${INFLUXDB_ORG}' (${#EXISTING_BUCKETS[@]}): ${EXISTING_BUCKETS[*]:-<none>}"

if [[ ${#MANIFEST_BUCKETS[@]} -eq 0 ]]; then
  echo "ERROR: No non-system buckets found in manifest '${MANIFEST_FILE}'." >&2
  exit 1
fi

CONFLICTS=()
if [[ ${#MANIFEST_BUCKETS[@]} -gt 0 && ${#EXISTING_BUCKETS[@]} -gt 0 ]]; then
  for mb in "${MANIFEST_BUCKETS[@]}"; do
    for eb in "${EXISTING_BUCKETS[@]}"; do
      if [[ "${mb}" == "${eb}" ]]; then
        CONFLICTS+=("${mb}")
        break
      fi
    done
  done
elif [[ "${DELETE_EXISTING_BUCKETS}" == true && ${#EXISTING_BUCKETS[@]} -gt 0 ]]; then
  # Fallback when manifest doesn't list bucket names explicitly
  for eb in "${EXISTING_BUCKETS[@]}"; do
    if [[ "${eb}" == collectd/* ]]; then
      CONFLICTS+=("${eb}")
    fi
  done
fi

if [[ ${#CONFLICTS[@]} -gt 0 ]]; then
  echo ""
  echo "========================================================================"
  echo "WARNING: BUCKET NAME CONFLICTS DETECTED IN ORG '${INFLUXDB_ORG}'"
  echo "========================================================================"
  echo "'influx restore' cannot restore a bucket if a bucket with the same name"
  echo "already exists. The following existing bucket(s) conflict with the backup:"
  echo ""
  for b in "${CONFLICTS[@]}"; do
    echo "  - ${b}"
  done
  echo ""
  echo "Deleting these buckets will PERMANENTLY ERASE all data currently stored"
  echo "in them before importing the backup!"
  echo ""

  SHOULD_DELETE=false
  if [[ "${DELETE_EXISTING_BUCKETS}" == true && "${ASSUME_YES}" == true ]]; then
    SHOULD_DELETE=true
  elif [[ "${ASSUME_YES}" == true ]]; then
    echo "ERROR: Conflicting buckets exist and --yes was given without --delete-existing-buckets." >&2
    echo "       Re-run with --delete-existing-buckets to confirm deletion." >&2
    exit 1
  else
    read -r -p "Delete the conflicting bucket(s) above and continue restore? Type 'DELETE' to confirm: " confirm
    if [[ "${confirm}" == "DELETE" ]]; then
      SHOULD_DELETE=true
    else
      echo "Cancelled. Existing buckets were NOT modified."
      exit 0
    fi
  fi

  if [[ "${SHOULD_DELETE}" == true ]]; then
    for b in "${CONFLICTS[@]}"; do
      echo "Deleting existing bucket: ${b}"
      "${DOCKER[@]}" exec "${CONTAINER_NAME}" \
        influx bucket delete \
          --org "${INFLUXDB_ORG}" \
          --token "${INFLUXDB_ADMIN_TOKEN}" \
          --name "${b}"
    done
  fi
fi

RESTORE_ARGS=(
  exec "${CONTAINER_NAME}"
  influx restore
  --token "${INFLUXDB_ADMIN_TOKEN}"
)

if [[ -n "${SOURCE_ORG}" && "${SOURCE_ORG}" != "${INFLUXDB_ORG}" ]]; then
  echo "Mapping backup organization '${SOURCE_ORG}' -> '${INFLUXDB_ORG}'"
  RESTORE_ARGS+=(--org "${SOURCE_ORG}" --new-org "${INFLUXDB_ORG}")
else
  RESTORE_ARGS+=(--org "${INFLUXDB_ORG}")
fi

RESTORE_ARGS+=("${CONTAINER_BACKUP_DIR}")

echo "Restoring backup into organization '${INFLUXDB_ORG}'..."
"${DOCKER[@]}" "${RESTORE_ARGS[@]}"

echo ""
echo "Current buckets in organization '${INFLUXDB_ORG}':"
"${DOCKER[@]}" exec "${CONTAINER_NAME}" \
  influx bucket list --org "${INFLUXDB_ORG}" --token "${INFLUXDB_ADMIN_TOKEN}"

echo ""
echo "Restore completed successfully."
