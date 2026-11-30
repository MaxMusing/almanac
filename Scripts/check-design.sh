#!/bin/bash
# Design-system rules that swift-format can't check (run by `make lint`):
# - icons are SF Symbols named in `Icon.Name` (a unit test checks each one exists), never
#   bundled image sets or symbol names typed inline
# - corner radii come from `DS.Radius` and use continuous corners
set -uo pipefail
cd "$(dirname "$0")/.."
status=0

fail() {
  echo "$1"
  echo "$2" | sed 's/^/  /'
  status=1
}

hits=$(rg -n 'Image\(systemName:|systemImage:|NSImage\(systemSymbolName' Almanac --glob '!**/Theme/Icon.swift')
[ -n "$hits" ] && fail "SF Symbols: name them in Icon.Name and use Icon / Image(icon:)." "$hits"

hits=$(find Almanac/Resources/Assets.xcassets -name '*.imageset' -o -name '*.symbolset')
[ -n "$hits" ] && fail "Icons are SF Symbols, not bundled image sets." "$hits"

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
