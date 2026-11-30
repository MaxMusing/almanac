#!/usr/bin/env bash
# Fills in bytes and indexSha256 for catalog map packs that lack them (needs Swift: run on a Mac).
# See Scripts/mappack_fill.py for options (--only, --verify, --jobs).
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 Scripts/mappack_fill.py "$@"
