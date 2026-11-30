#!/usr/bin/env bash
# Builds the map pack tool from the app's own PMTiles sources and runs it.
set -euo pipefail
cd "$(dirname "$0")/.."
bin=build/mappack
mkdir -p build
if [[ ! -x $bin || Almanac/Maps/PMTiles.swift -nt $bin || Almanac/Maps/PMTilesExtractor.swift -nt $bin || Scripts/mappack/main.swift -nt $bin ]]; then
  swiftc -O -o "$bin" Almanac/Maps/PMTiles.swift Almanac/Maps/PMTilesExtractor.swift Scripts/mappack/main.swift 2>&1 | grep -v "^$" || true
fi
exec "$bin" "$@"
