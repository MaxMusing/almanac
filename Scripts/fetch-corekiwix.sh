#!/bin/bash
# Fetches CoreKiwix.xcframework into Vendor/ (used by `make bootstrap` and CI).
#
# No module.modulemap goes into the framework's Headers: Xcode copies those headers
# into $(BUILT_PRODUCTS_DIR)/include, so a modulemap there is seen twice and clang fails
# with "Redefinition of module 'CoreKiwix'". The app only includes zim/*.h from
# AlmanacZimBridge.mm and never imports a CoreKiwix module.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="14.2.1-2"
URL="https://download.kiwix.org/release/libkiwix/libkiwix_xcframework-${VERSION}.tar.gz"
DEST="Vendor/CoreKiwix.xcframework"

if [ ! -f "$DEST/Info.plist" ]; then
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  echo "Fetching CoreKiwix ${VERSION}…"
  curl -fL --retry 3 -o "$tmp/kiwix.tar.gz" "$URL"
  tar -xzf "$tmp/kiwix.tar.gz" -C "$tmp"
  src=$(find "$tmp" -name 'CoreKiwix.xcframework' -type d | head -1)
  [ -n "$src" ] || { echo "CoreKiwix.xcframework not found in $URL" >&2; exit 1; }
  mkdir -p Vendor
  rm -rf "$DEST"
  cp -R "$src" "$DEST"
fi

# Earlier bootstraps copied a modulemap into every slice; remove it.
find "$DEST" -path '*/Headers/module.modulemap' -delete
echo "CoreKiwix ready at $DEST"
