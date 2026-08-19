#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

echo "Checking backend"
(cd "$ROOT/backend" && cargo fmt --check && cargo check)

echo "Checking daemon"
(cd "$ROOT/daemon" && cargo fmt --check && cargo check)

if command -v flutter >/dev/null 2>&1; then
  echo "Analyzing Flutter frontend"
  (cd "$ROOT/frontend" && flutter analyze)
else
  echo "flutter not found; skipped frontend analyze"
fi
