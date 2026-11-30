#!/bin/bash
# Design-system rules that swift-format can't check (run by `make lint`):
# - icons go through `Icon` (Phosphor), not SF Symbols
# - corner radii come from `DS.Radius` and use continuous corners
set -uo pipefail
cd "$(dirname "$0")/.."
status=0

fail() {
  echo "$1"
  echo "$2" | sed 's/^/  /'
  status=1
}

hits=$(rg -n 'Image\(systemName:|systemImage:|NSImage\(systemSymbolName' Almanac )
[ -n "$hits" ] && fail "SF Symbols: use Icon (Almanac/Theme/Icon.swift) instead." "$hits"

hits=$(rg -n 'RoundedRectangle\(cornerRadius:' Almanac | rg -v 'style: \.continuous')
[ -n "$hits" ] && fail "Rounded rectangles need style: .continuous." "$hits"

hits=$(rg -n 'Capsule\(\)|\.rect\(cornerRadius: [^)]*\)' Almanac | rg -v 'style: \.continuous')
[ -n "$hits" ] && fail "Capsules and .rect shapes need style: .continuous." "$hits"

hits=$(rg -n 'cornerRadius: [0-9]' Almanac --glob '!**/Theme/Theme.swift')
[ -n "$hits" ] && fail "Corner radii come from DS.Radius." "$hits"

for f in $(rg -l '\.cornerRadius = ' Almanac); do
  rg -q 'cornerCurve = \.continuous' "$f" || fail "CALayer corners need cornerCurve = .continuous." "$f"
done

[ $status -eq 0 ] && echo "Design rules: OK"
exit $status
