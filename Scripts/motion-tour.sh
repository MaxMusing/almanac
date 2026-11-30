#!/bin/bash
# Record scripted interactions on the real Almanac window into <out-dir>/<scene>.mov and log
# main-thread frame pacing per scene. Runs on a throwaway data root linked to the real models
# and Library, like ui-tour.sh. Clicks and keys are in-process events; the cursor never moves.
#
#   Scripts/motion-tour.sh <out-dir> [--only m1-palette,m3-reader] [--appearance dark]
#   Scripts/motion-tour.sh <out-dir> --slow-motion 4          # Debug: every animation 4x slower
#   TOUR_TIMEOUT=600 Scripts/motion-tour.sh <out-dir> --only m6-stream --e2e "question"
#   TOUR_NO_VIDEO=1 Scripts/motion-tour.sh <out-dir> ...       # frame pacing only, no capture load
#   Scripts/motion-tour.sh <out-dir> --only m5-onboarding --reduce-motion   # bare flags go last
set -euo pipefail
OUT="${1:?usage: motion-tour.sh <out-dir> [app args]}"
shift
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT_DIR/build/Build/Products/Debug/Almanac.app/Contents/MacOS/Almanac"
REAL="$HOME/Library/Application Support/Almanac"
TOUR_ROOT="${TMPDIR:-/tmp}/almanac-motion-data"

rm -rf "$TOUR_ROOT"
mkdir -p "$TOUR_ROOT" "$OUT"
for d in models library; do
  [ -d "$REAL/$d" ] && ln -s "$REAL/$d" "$TOUR_ROOT/$d"
done
rm -f "$OUT/tour.log"

# AppKit reads "-key value" pairs and treats any leftover word as a file to open, and then
# SwiftUI opens no window and the tour never starts. So a bare flag (--reduce-motion) must
# come last, and this option goes first; it also keeps tours out of the real window state.
ALMANAC_DATA_ROOT="$TOUR_ROOT" "$APP" -ApplePersistenceIgnoreState YES --motion-tour "$OUT" "$@" &
PID=$!
for _ in $(seq 1 $(( ${TOUR_TIMEOUT:-180} * 2 ))); do
  kill -0 "$PID" 2>/dev/null || break
  sleep 0.5
done
kill "$PID" 2>/dev/null || true
cat "$OUT/tour.log" 2>/dev/null || true
