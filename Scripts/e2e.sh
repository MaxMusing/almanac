#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

FIX="$ROOT/fixtures/wikipedia_en_ray-charles_mini.zim"
if [[ ! -f "$FIX" ]]; then
  echo "Missing fixture $FIX — run make bootstrap"
  exit 1
fi

echo "E2E: verifying ZIM fixture opens via bridge unit tests"
make test
echo "E2E smoke OK (full chat e2e requires a downloaded model under Application Support)"
