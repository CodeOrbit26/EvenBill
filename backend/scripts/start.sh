#!/bin/sh
set -eu

RUN_MIGRATIONS="${RUN_MIGRATIONS_ON_STARTUP:-false}"
WORKERS="${UVICORN_WORKERS:-1}"
PORT_NUM="${PORT:-8000}"

case "$RUN_MIGRATIONS" in
  true|TRUE|1|yes|YES)
    echo "[startup] RUN_MIGRATIONS_ON_STARTUP=$RUN_MIGRATIONS -> applying Alembic migrations"
    python -m scripts.run_migrations
    ;;
  *)
    echo "[startup] Skipping Alembic migrations at container boot (RUN_MIGRATIONS_ON_STARTUP=$RUN_MIGRATIONS)"
    ;;
esac

echo "[startup] Starting Uvicorn (workers=$WORKERS, port=$PORT_NUM)"
exec uvicorn app.main:app \
  --host 0.0.0.0 \
  --port "$PORT_NUM" \
  --workers "$WORKERS" \
  --proxy-headers \
  --forwarded-allow-ips=*
