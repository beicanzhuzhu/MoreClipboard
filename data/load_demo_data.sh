#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
BACKEND_DIR="${BACKEND_DIR:-$PACKAGE_ROOT/backend}"

DATABASE_URL="${DATABASE_URL:-postgres://postgres:postgres@localhost:5432/moreclipboard}"
LOCAL_OBJECT_STORE_DIR="${LOCAL_OBJECT_STORE_DIR:-$BACKEND_DIR/var/object-store}"
DATA_SQL="${DATA_SQL:-$SCRIPT_DIR/demo_data.sql}"
OBJECT_STORE_EXPORT_DIR="${OBJECT_STORE_EXPORT_DIR:-$SCRIPT_DIR/object-store}"
PSQL="${PSQL:-psql}"

usage() {
    cat <<EOF
Usage:
  DATABASE_URL='postgres://...' ./data/load_demo_data.sh --yes

Imports exported demo data for the MoreClipboard database course project.

This script does not generate INSERT values by itself. It:
  1. runs backend migration SQL to create tables and indexes;
  2. imports data from data/demo_data.sql exported by pg_dump;
  3. copies exported object-store files into the backend object-store directory.

Environment:
  DATABASE_URL               PostgreSQL connection URL
  BACKEND_DIR                backend source directory, defaults to ./backend
  LOCAL_OBJECT_STORE_DIR     target object-store directory
  DATA_SQL                   exported data file, defaults to ./data/demo_data.sql
  OBJECT_STORE_EXPORT_DIR    exported object-store directory, defaults to ./data/object-store
  PSQL                       psql binary, defaults to psql

This script truncates demo tables before importing data.
EOF
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    usage
    exit 0
fi

if [[ "${1:-}" != "--yes" ]]; then
    echo "This will TRUNCATE shares, friendships, clipboard_items, objects, users." >&2
    read -r -p "Continue importing demo data? [y/N] " answer
    case "$answer" in
        y|Y|yes|YES) ;;
        *) echo "aborted" >&2; exit 1 ;;
    esac
fi

need_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "missing required command: $1" >&2
        exit 1
    fi
}

need_cmd "$PSQL"
need_cmd cp

MIGRATION_FILE="$BACKEND_DIR/migrations/20260427000000_init.sql"
if [[ ! -f "$MIGRATION_FILE" ]]; then
    echo "migration file not found: $MIGRATION_FILE" >&2
    exit 1
fi
if [[ ! -f "$DATA_SQL" ]]; then
    echo "exported data file not found: $DATA_SQL" >&2
    exit 1
fi
if [[ ! -d "$OBJECT_STORE_EXPORT_DIR/objects" ]]; then
    echo "exported object-store not found: $OBJECT_STORE_EXPORT_DIR/objects" >&2
    exit 1
fi

echo "Applying migration: $MIGRATION_FILE"
"$PSQL" "$DATABASE_URL" -v ON_ERROR_STOP=1 -f "$MIGRATION_FILE"

echo "Clearing old demo rows"
"$PSQL" "$DATABASE_URL" -v ON_ERROR_STOP=1 -c "TRUNCATE shares, friendships, clipboard_items, objects, users RESTART IDENTITY CASCADE;"

echo "Importing exported database data: $DATA_SQL"
"$PSQL" "$DATABASE_URL" -v ON_ERROR_STOP=1 -f "$DATA_SQL"

echo "Copying object-store files into: $LOCAL_OBJECT_STORE_DIR"
mkdir -p "$LOCAL_OBJECT_STORE_DIR"
SOURCE_OBJECT_STORE="$(cd -- "$OBJECT_STORE_EXPORT_DIR" && pwd -P)"
TARGET_OBJECT_STORE="$(cd -- "$LOCAL_OBJECT_STORE_DIR" && pwd -P)"
if [[ "$SOURCE_OBJECT_STORE" == "$TARGET_OBJECT_STORE" ]]; then
    echo "Object-store source and target are the same; skipped copy."
else
    cp -a "$OBJECT_STORE_EXPORT_DIR/." "$LOCAL_OBJECT_STORE_DIR/"
fi

echo "Done. Demo accounts: alice/bob/carol/dave, password: 123456"
