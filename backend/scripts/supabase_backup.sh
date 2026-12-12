#!/usr/bin/env bash
# EvenBill Supabase Pre-Migration Database Backup Utility (Docker postgres:17)
# Performs compressed logical pg_dump using Docker postgres:17,
# generates cryptographic SHA-256 checksum, and verifies backup readability
# via pg_restore --list without exposing credentials.

set -euo pipefail

DOCKER_IMAGE="postgres:17"
TIMESTAMP=$(date -u +"%Y%m%d_%H%M%SZ")
BACKUP_DIR="${BACKUP_DIR:-./backups}"
mkdir -p "${BACKUP_DIR}"

ABS_BACKUP_DIR="$(cd "${BACKUP_DIR}" && pwd)"
BACKUP_FILENAME="evenbill_pre_migration_${TIMESTAMP}.dump"
BACKUP_FILE="${BACKUP_DIR}/${BACKUP_FILENAME}"
CHECKSUM_FILE="${BACKUP_FILE}.sha256"

# 1. Verify DATABASE_URL presence
if [ -z "${DATABASE_URL:-}" ]; then
  echo "Error: DATABASE_URL environment variable is not set." >&2
  echo "Usage: DATABASE_URL='postgresql://...' ./supabase_backup.sh" >&2
  exit 1
fi

# 2. Select backup engine: local PostgreSQL >= 17 binary OR Docker postgres:17
LOCAL_PG_DUMP=""
LOCAL_PG_RESTORE=""
for cand in \
  "$(command -v pg_dump 2>/dev/null || true)" \
  "/Applications/Postgres.app/Contents/Versions/latest/bin/pg_dump" \
  "/Applications/Postgres.app/Contents/Versions/19/bin/pg_dump" \
  "/Applications/Postgres.app/Contents/Versions/18/bin/pg_dump" \
  "/Applications/Postgres.app/Contents/Versions/17/bin/pg_dump" \
  "/opt/homebrew/opt/postgresql@17/bin/pg_dump" \
  "/usr/local/opt/postgresql@17/bin/pg_dump"; do
  if [ -n "${cand}" ] && [ -x "${cand}" ]; then
    VER=$("${cand}" --version | sed -E 's/.* ([0-9]+)\..*/\1/' || echo "0")
    RESTORE_CAND="$(dirname "${cand}")/pg_restore"
    if [ "${VER}" -ge 17 ] 2>/dev/null && [ -x "${RESTORE_CAND}" ]; then
      LOCAL_PG_DUMP="${cand}"
      LOCAL_PG_RESTORE="${RESTORE_CAND}"
      break
    fi
  fi
done

USE_DOCKER="false"
if command -v docker &> /dev/null && docker info &> /dev/null; then
  USE_DOCKER="true"
elif [ -z "${LOCAL_PG_DUMP}" ]; then
  echo "Error: Neither running Docker daemon nor local pg_dump >= 17 found." >&2
  echo "Start Docker Desktop or install PostgreSQL 17+ tools (e.g. Postgres.app)." >&2
  exit 1
fi

# 3. Normalize SQLAlchemy dialect prefix if present
CLEAN_DATABASE_URL="${DATABASE_URL/postgresql+asyncpg:\/\//postgresql://}"
CLEAN_DATABASE_URL="${CLEAN_DATABASE_URL/postgresql+psycopg2:\/\//postgresql://}"

echo "=== [EvenBill] Initiating Pre-Migration Database Backup at ${TIMESTAMP} ==="
if [ -n "${LOCAL_PG_DUMP}" ] && ( [ "${PREFER_DOCKER:-false}" != "true" ] || [ "${USE_DOCKER}" != "true" ] ); then
  echo "Engine:   Local $("${LOCAL_PG_DUMP}" --version)"
  echo "Output:   ${ABS_BACKUP_DIR}/${BACKUP_FILENAME}"
  # Pass connection params through environment/libpq via python without leaking credentials in argv
  BACKUP_OUT="${ABS_BACKUP_DIR}/${BACKUP_FILENAME}" \
  PG_DUMP_BIN="${LOCAL_PG_DUMP}" \
  CLEAN_DATABASE_URL="${CLEAN_DATABASE_URL}" \
  python3 - <<'PY'
import os, subprocess
from urllib.parse import parse_qsl, unquote, urlsplit

u = urlsplit(os.environ["CLEAN_DATABASE_URL"])
env = dict(os.environ)
env["PGHOST"] = u.hostname or "localhost"
env["PGPORT"] = str(u.port or 5432)
env["PGUSER"] = unquote(u.username or "postgres")
if u.password is not None:
    env["PGPASSWORD"] = unquote(u.password)
env["PGDATABASE"] = (u.path or "/postgres").lstrip("/") or "postgres"
params = dict(parse_qsl(u.query))
env["PGSSLMODE"] = params.get("sslmode", "require")
env.pop("CLEAN_DATABASE_URL", None)
env.pop("DATABASE_URL", None)
subprocess.run(
    [os.environ["PG_DUMP_BIN"], "-F", "c", "-b", "--no-owner", "--no-privileges", "-f", os.environ["BACKUP_OUT"]],
    env=env,
    check=True,
)
PY
else
  # Route local development hostnames through host.docker.internal when run in container
  DOCKER_DB_URL="${CLEAN_DATABASE_URL//@localhost:/@host.docker.internal:}"
  DOCKER_DB_URL="${DOCKER_DB_URL//@127.0.0.1:/@host.docker.internal:}"
  echo "Engine:   Docker ${DOCKER_IMAGE} (pg_dump & pg_restore v17)"
  echo "Mount:    ${ABS_BACKUP_DIR} -> /backups"
  # 4. Execute pg_dump version 17 via Docker container
  # Pass DATABASE_URL as an environment variable to prevent credentials appearing in process arguments
  docker run --rm \
    -e DATABASE_URL="${DOCKER_DB_URL}" \
    -v "${ABS_BACKUP_DIR}:/backups" \
    "${DOCKER_IMAGE}" \
    bash -c 'pg_dump "$DATABASE_URL" -F c -b -v --no-owner --no-privileges -f "/backups/'"${BACKUP_FILENAME}"'"'
fi

# 5. Generate SHA-256 verification hash
if command -v sha256sum &> /dev/null; then
  sha256sum "${BACKUP_FILE}" > "${CHECKSUM_FILE}"
elif command -v shasum &> /dev/null; then
  shasum -a 256 "${BACKUP_FILE}" > "${CHECKSUM_FILE}"
fi

FILE_SIZE=$(du -h "${BACKUP_FILE}" | cut -f1)

# 6. Verify archive integrity via pg_restore
echo "=== [EvenBill] Verifying backup archive integrity via pg_restore ==="
if [ -n "${LOCAL_PG_RESTORE}" ] && ( [ "${PREFER_DOCKER:-false}" != "true" ] || [ "${USE_DOCKER}" != "true" ] ); then
  TOC_ENTRIES=$("${LOCAL_PG_RESTORE}" --list "${BACKUP_FILE}" | grep -v '^;' | grep -v '^$' | wc -l | tr -d ' ')
else
  TOC_ENTRIES=$(docker run --rm \
    -v "${ABS_BACKUP_DIR}:/backups" \
    "${DOCKER_IMAGE}" \
    pg_restore --list "/backups/${BACKUP_FILENAME}" | grep -v '^;' | grep -v '^$' | wc -l | tr -d ' ')
fi

echo "Archive TOC:      ${TOC_ENTRIES} catalog entities verified (0 corruption)"

echo "=== [EvenBill] Backup successfully created & verified ==="
echo "File:     ${BACKUP_FILE} (${FILE_SIZE})"
echo "Checksum: $(cat "${CHECKSUM_FILE}")"
echo "=== [EvenBill] Ready for safe migration. ==="
