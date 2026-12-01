#!/bin/bash
# Builds dist/Almanac.dmg: Release build → inside-out ad-hoc code signing → DMG → checksum
# → Sparkle appcast. Used by `make release` and .github/workflows/release.yml.
#
# Releases are ad-hoc signed (`codesign --sign -`) and not notarized: there's no Apple Developer
# account. Updates are still safe: Sparkle checks every update's EdDSA signature against the
# public key in the installed app.
#
#   VERSION                 0.1.0 or 0.1.0-rc1 (default: exact v* tag at HEAD, else project.yml)
#   BUILD                   CFBundleVersion (default: git rev-list --count HEAD)
#   SPARKLE_PUBLIC_ED_KEY   overrides the public key committed in project.yml (optional)
#   SPARKLE_PRIVATE_KEY     signs the DMG for Sparkle and writes dist/appcast.xml
#   RELEASE_TAG             tag the appcast points at (default: v$VERSION)
#
# Writes version/build/appcast to $GITHUB_OUTPUT when that is set.
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME=Almanac
DIST=dist
DERIVED=build
ENTITLEMENTS=Support/Almanac.entitlements
APP="$DIST/$APP_NAME.app"
DMG="$DIST/$APP_NAME.dmg"

step() { printf '\n==> %s\n' "$*"; }
die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

# --- Version ---------------------------------------------------------------------------------

if [[ -z "${VERSION:-}" ]]; then
  if tag=$(git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null); then
    VERSION="${tag#v}"
  else
    VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\} *$/\1/p' project.yml | head -n 1)
  fi
fi
VERSION="${VERSION#v}"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}(-[0-9A-Za-z.]+)?$ ]] || die "VERSION '$VERSION' should look like 0.1.0 or 0.1.0-rc1"
MARKETING_VERSION="${VERSION%%-*}"
BUILD="${BUILD:-$(git rev-list --count HEAD)}"
[[ "$BUILD" =~ ^[0-9]+$ ]] || die "BUILD '$BUILD' should be a whole number"
RELEASE_TAG="${RELEASE_TAG:-v$VERSION}"
# An override key may carry a trailing newline; Sparkle needs bare base64. Unset or empty means
# the key committed in project.yml.
SPARKLE_PUBLIC_ED_KEY="$(printf '%s' "${SPARKLE_PUBLIC_ED_KEY:-}" | tr -d '[:space:]')"
build_settings=(MARKETING_VERSION="$MARKETING_VERSION" CURRENT_PROJECT_VERSION="$BUILD")
[[ -n "$SPARKLE_PUBLIC_ED_KEY" ]] && build_settings+=(SPARKLE_PUBLIC_ED_KEY="$SPARKLE_PUBLIC_ED_KEY")

echo "Almanac $VERSION (CFBundleShortVersionString $MARKETING_VERSION, build $BUILD)"

# --- Build -----------------------------------------------------------------------------------

step "Building Release (arm64)"
xcodegen generate
xcodebuild \
  -project "$APP_NAME.xcodeproj" \
  -scheme "$APP_NAME" \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  -destination 'platform=macOS,arch=arm64' \
  -skipMacroValidation \
  -skipPackagePluginValidation \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO \
  "${build_settings[@]}" \
  build

mkdir -p "$DIST"
rm -rf "$APP" "$DMG" "$DMG.sha256" "$DIST/appcast.xml" "$DIST/dmg-root"
ditto "$DERIVED/Build/Products/Release/$APP_NAME.app" "$APP"

# --- Sign inside-out -------------------------------------------------------------------------

# Ad-hoc, with the hardened runtime OFF: an ad-hoc app with the hardened runtime can't load
# ad-hoc signed frameworks like Sparkle (library validation treats each ad-hoc signature as a
# different team, and dyld refuses to launch the app).
# Sparkle is fine with ad-hoc: an update installs when its EdDSA signature matches the old app's
# public key and the new app has a valid code signature, whatever the signing identity.
sign() { codesign --force --sign - "$@"; }

step "Signing nested code"
sparkle="$APP/Contents/Frameworks/Sparkle.framework"
main_exe="$APP/Contents/MacOS/$APP_NAME"

# Loose Mach-O files (dylibs, helpers, anything inside resource bundles), deepest first.
# Sparkle.framework is signed separately below, the way Sparkle documents it.
while IFS= read -r f; do
  [[ "$f" == "$main_exe" || "$f" == "$sparkle"/* ]] && continue
  [[ "$(file -b "$f")" == Mach-O* ]] || continue
  echo "  $f"
  sign "$f"
done < <(find "$APP/Contents" -type f -not -path '*/_CodeSignature/*' | awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-)

# Nested bundles other than Sparkle's, deepest first.
while IFS= read -r b; do
  [[ "$b" == "$sparkle" || "$b" == "$sparkle"/* ]] && continue
  echo "  $b"
  sign "$b"
done < <(find "$APP/Contents" -type d \( -name '*.framework' -o -name '*.xpc' -o -name '*.app' -o -name '*.appex' \) |
  awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-)

# Sparkle for a non-sandboxed app: https://sparkle-project.org/documentation/sandboxing/#code-signing
if [[ -d "$sparkle" ]]; then
  sparkle_version="$sparkle/Versions/$(readlink "$sparkle/Versions/Current")"
  echo "  $sparkle"
  for xpc in "$sparkle_version"/XPCServices/*.xpc; do
    [[ -e "$xpc" ]] || continue
    # Downloader.xpc carries its own (sandbox) entitlements; keep them.
    sign --preserve-metadata=entitlements "$xpc"
  done
  [[ -e "$sparkle_version/Autoupdate" ]] && sign "$sparkle_version/Autoupdate"
  [[ -e "$sparkle_version/Updater.app" ]] && sign "$sparkle_version/Updater.app"
  sign "$sparkle"
fi

step "Signing $APP"
sign --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --display --verbose=2 "$APP" 2>&1 | grep -E '^(Identifier|Signature|CodeDirectory)' || true

# --- DMG -------------------------------------------------------------------------------------

step "Creating $DMG"
stage="$DIST/dmg-root"
mkdir -p "$stage"
ditto "$APP" "$stage/$APP_NAME.app"
ln -s /Applications "$stage/Applications"
# hdiutil occasionally fails with "Resource busy" on CI runners; retry a few times.
for attempt in 1 2 3 4 5; do
  if hdiutil create -volname "$APP_NAME" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$DMG"; then
    break
  fi
  [[ $attempt -lt 5 ]] || die "hdiutil create failed"
  echo "hdiutil failed (attempt $attempt); retrying…"
  sleep $((attempt * 5))
done
rm -rf "$stage"

# --- Checksum and appcast --------------------------------------------------------------------

(cd "$DIST" && shasum -a 256 "$APP_NAME.dmg" >"$APP_NAME.dmg.sha256")

appcast=false
if [[ -n "${SPARKLE_PRIVATE_KEY:-}" ]]; then
  step "Writing $DIST/appcast.xml"
  VERSION="$VERSION" BUILD="$BUILD" RELEASE_TAG="$RELEASE_TAG" DERIVED="$DERIVED" \
    bash Scripts/make-appcast.sh "$DMG" "$DIST/appcast.xml"
  appcast=true
else
  echo "warning: SPARKLE_PRIVATE_KEY not set; skipping appcast.xml (no Sparkle update for this release)" >&2
fi

# --- Summary ---------------------------------------------------------------------------------

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "version=$VERSION"
    echo "build=$BUILD"
    echo "appcast=$appcast"
  } >>"$GITHUB_OUTPUT"
fi

echo
echo "================================================================"
echo " $DMG  —  Almanac $VERSION (build $BUILD)"
echo " Signed:     Ad-hoc signed (not notarized by Apple)"
echo " Appcast:    $([[ "$appcast" == true ]] && echo "$DIST/appcast.xml" || echo "none")"
echo " SHA-256:    $(cut -d' ' -f1 "$DMG.sha256")"
echo "================================================================"
