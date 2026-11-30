#!/bin/bash
# Run the fixed agent question set through the real chat pipeline and installed model,
# with the window hidden, on a throwaway data root that links to the real models and Library.
# Writes results.json (answers, tool calls, sources given to the model) and results.md.
#
#   Scripts/agent-eval.sh <out-dir> [--only f1,m2]
#   EVAL_QUESTIONS=path/to/questions.json Scripts/agent-eval.sh <out-dir>
#   EVAL_MODELS=path/to/models EVAL_APP=path/to/Almanac.app Scripts/agent-eval.sh <out-dir>
set -euo pipefail
OUT="${1:?usage: agent-eval.sh <out-dir> [--only ids]}"
shift
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="${EVAL_APP:-$ROOT_DIR/build/Build/Products/Debug/Almanac.app}/Contents/MacOS/Almanac"
QUESTIONS="${EVAL_QUESTIONS:-$ROOT_DIR/Scripts/agent_eval_questions.json}"
REAL="$HOME/Library/Application Support/Almanac"
EVAL_ROOT="${TMPDIR:-/tmp}/almanac-eval-data"

rm -rf "$EVAL_ROOT"
mkdir -p "$EVAL_ROOT" "$OUT"
ln -s "${EVAL_MODELS:-$REAL/models}" "$EVAL_ROOT/models"
[ -d "$REAL/library" ] && ln -s "$REAL/library" "$EVAL_ROOT/library"
rm -f "$OUT/tour.log"

# Bare flags must come last (see ui-tour.sh).
ALMANAC_DATA_ROOT="$EVAL_ROOT" "$APP" -ApplePersistenceIgnoreState YES \
  --agent-eval "$OUT" --eval-questions "$QUESTIONS" "$@" &
PID=$!
for _ in $(seq 1 $(( ${EVAL_TIMEOUT:-1800} * 2 ))); do
  kill -0 "$PID" 2>/dev/null || break
  sleep 0.5
done
kill "$PID" 2>/dev/null || true
cat "$OUT/tour.log" 2>/dev/null || true
