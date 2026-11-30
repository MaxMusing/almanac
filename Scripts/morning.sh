#!/usr/bin/env bash
# Quick path for Max after the overnight build.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== Almanac morning =="
echo "Repo: $(pwd)"
echo

if [[ ! -d Vendor/CoreKiwix.xcframework ]]; then
  echo "CoreKiwix missing — running bootstrap…"
  make bootstrap
else
  make gen
fi

make build
echo
echo "App: build/Build/Products/Debug/Almanac.app"
echo "Data: ~/Library/Application Support/Almanac"
echo
ls -lh "$HOME/Library/Application Support/Almanac/models" 2>/dev/null || true
ls -lh "$HOME/Library/Application Support/Almanac/library" 2>/dev/null || true
echo
echo "Launching…"
open "build/Build/Products/Debug/Almanac.app"
