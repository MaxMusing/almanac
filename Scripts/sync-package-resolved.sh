#!/bin/bash
# Copies the committed Package.resolved into the generated Xcode project, where Xcode reads it:
# Almanac.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved. Run after every
# `xcodegen generate` (`make gen` and Scripts/release.sh do), then build with
# `-onlyUsePackageVersionsFromResolvedFile` so SwiftPM uses exactly these versions and never picks
# newer ones on its own. To move to newer versions: `make update-packages` (docs/MAINTAINING.md).
set -euo pipefail
cd "$(dirname "$0")/.."

src=Package.resolved
dest=Almanac.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved

if [[ ! -f "$src" ]]; then
  echo "error: $src is missing from the repository root. It pins every Swift package version." >&2
  echo "       Restore it (git checkout -- $src), or run 'make update-packages' to resolve afresh." >&2
  exit 1
fi
[[ -d Almanac.xcodeproj ]] || {
  echo "error: Almanac.xcodeproj not found; run xcodegen generate first" >&2
  exit 1
}
mkdir -p "$(dirname "$dest")"
cp "$src" "$dest"
