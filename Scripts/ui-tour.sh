#!/bin/bash
# Snapshot every screen of the real Almanac window (light + dark) into a folder.
# Runs on a throwaway data root that links to the real models and Library, so threads
# and preferences are never touched.
#
#   Scripts/ui-tour.sh <out-dir> [--only 03-chat-empty,06-chat-answer] [--appearance dark]
#   TOUR_TIMEOUT=600 Scripts/ui-tour.sh <out-dir> --only 20-e2e-answer,21-e2e-reader --e2e "question"
set -euo pipefail
OUT="${1:?usage: ui-tour.sh <out-dir> [app args]}"
shift
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT_DIR/build/Build/Products/Debug/Almanac.app/Contents/MacOS/Almanac"
REAL="$HOME/Library/Application Support/Almanac"
TOUR_ROOT="${TMPDIR:-/tmp}/almanac-tour-data"

rm -rf "$TOUR_ROOT"
mkdir -p "$TOUR_ROOT" "$OUT"
for d in models library; do
  [ -d "$REAL/$d" ] && ln -s "$REAL/$d" "$TOUR_ROOT/$d"
done
# TOUR_MAPS points at a folder of test map packs instead of the real ones.
MAPS="${TOUR_MAPS:-$REAL/maps}"
[ -d "$MAPS" ] && ln -s "$MAPS" "$TOUR_ROOT/maps"
rm -f "$OUT/tour.log"

# AppKit reads "-key value" pairs and treats any leftover word as a file to open, and then
# SwiftUI opens no window and the tour never starts. So a bare flag must come last, and this
# option goes first; it also keeps tours out of the real window state.
ALMANAC_DATA_ROOT="$TOUR_ROOT" "$APP" -ApplePersistenceIgnoreState YES --ui-tour "$OUT" "$@" &
PID=$!
for _ in $(seq 1 $(( ${TOUR_TIMEOUT:-120} * 2 ))); do
  kill -0 "$PID" 2>/dev/null || break
  sleep 0.5
done
kill "$PID" 2>/dev/null || true
cat "$OUT/tour.log" 2>/dev/null || true
