#!/usr/bin/env bash
# Builds Almanac's map packs from a Protomaps daily build and hosts them as assets on a GitHub
# release of MaxMusing/almanac (a prerelease that never becomes the repo's latest release).
#
# When: whenever the maps should be refreshed (a few times a year), or after changing a pack's
# recipe (bbox/maxzoom) or adding a pack in catalog/catalog.json. Updates are manual, like models.
# How long: every pack is read from Protomaps and uploaded, about 150 GB in all; plan on several
# hours (it's resumable). Run --dry-run first: it lists each pack's size and flags any near the limit.
# Disk: one pack (< 2 GB) per job at a time.
#
#   Scripts/update-maps.sh [--build 20261130|latest] [--tag maps-2026-11] [--only id,id] [--jobs N]
#                          [--dry-run] [--no-upload]
#
#   --build      Protomaps build (default: latest, from build-metadata.protomaps.dev)
#   --tag        release tag (default: maps-YYYY-MM of the build)
#   --only       just these catalog ids
#   --dry-run    list what would be built, with sizes from `pmtiles extract --dry-run`; changes nothing
#   --no-upload  build and hash locally into build/maps/, without touching the release or the catalog
#
# It's resumable: packs already on the release for this build and tag (same size) are skipped.
# Then: `make catalog-check`, review the diff and commit catalog/catalog.json. Never commits or pushes.
# Needs: python3, go-pmtiles (`brew install pmtiles`, or PMTILES=/path/to/pmtiles) and gh (logged in).
set -euo pipefail
cd "$(dirname "$0")/.."
PMTILES="${PMTILES:-$(command -v pmtiles || true)}"
if [[ -z "$PMTILES" || ! -x "$PMTILES" ]]; then
  echo "go-pmtiles not found: brew install pmtiles, or set PMTILES=/path/to/pmtiles" >&2
  exit 1
fi
export PMTILES
exec python3 Scripts/update_maps.py "$@"
