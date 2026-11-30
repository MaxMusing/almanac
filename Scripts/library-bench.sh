#!/bin/bash
# Opens ~30 Library articles every way a person can (home, search, links, back/forward,
# quick re-clicks, recents, chat citations, after a web content crash) in the real app and
# checks each one is shown with text on screen. Times are request → shown, in ms.
# Runs on a throwaway data root that links to the real Library. Exits 1 on any stall or blank.
#
#   [BENCH_APPEARANCE=dark] Scripts/library-bench.sh <out-dir>
set -euo pipefail
OUT="${1:?usage: library-bench.sh <out-dir> [app args]}"
shift
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT_DIR/build/Build/Products/Debug/Almanac.app/Contents/MacOS/Almanac"
REAL="$HOME/Library/Application Support/Almanac"
BENCH_ROOT="${TMPDIR:-/tmp}/almanac-bench-data"

rm -rf "$BENCH_ROOT"
mkdir -p "$BENCH_ROOT" "$OUT"
[ -d "$REAL/library" ] && ln -s "$REAL/library" "$BENCH_ROOT/library"
rm -f "$OUT/tour.log" "$OUT"/fail-*.png

# The flag goes first: AppKit treats a bare trailing word as a file to open (see ui-tour.sh).
set +e
ALMANAC_DATA_ROOT="$BENCH_ROOT" "$APP" -ApplePersistenceIgnoreState YES --library-bench "$OUT" --appearance "${BENCH_APPEARANCE:-light}" "$@" &
PID=$!
for _ in $(seq 1 $(( ${BENCH_TIMEOUT:-240} * 2 ))); do
  kill -0 "$PID" 2>/dev/null || break
  sleep 0.5
done
if kill -0 "$PID" 2>/dev/null; then
  kill "$PID"
  echo "library-bench: timed out"
  STATUS=2
else
  wait "$PID"
  STATUS=$?
fi
cat "$OUT/tour.log" 2>/dev/null || true
exit $STATUS
