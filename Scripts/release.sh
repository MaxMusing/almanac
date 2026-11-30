#!/bin/bash
# Builds dist/Almanac.dmg: Release build → inside-out code signing → DMG → notarize + staple
# → checksum → Sparkle appcast. Used by `make release` and .github/workflows/release.yml.
#
# Everything past the build is controlled by environment variables; with none set you get an
# ad-hoc signed, NOT notarized DMG (fine for local testing).
#
#   VERSION                 0.1.0 or 0.1.0-rc1 (default: exact v* tag at HEAD, else project.yml)
#   BUILD                   CFBundleVersion (default: git rev-list --count HEAD)
#   SIGN_IDENTITY           "Developer ID Application: Name (TEAMID)" (default: "-", ad-hoc)
#   SIGN_KEYCHAIN           keychain holding the identity (optional)
#   APPLE_TEAM_ID           if set, the signed app's Team ID must match
#   NOTARY_KEY_ID           App Store Connect API key ID     ┐
#   NOTARY_ISSUER_ID        App Store Connect issuer ID      ├ all three → notarize + staple
#   NOTARY_KEY_PATH         path to the AuthKey_*.p8 file    ┘
#   SPARKLE_PUBLIC_ED_KEY   baked into Info.plist; empty = the app never checks for updates
#   SPARKLE_ED_PRIVATE_KEY  signs the DMG for Sparkle and writes dist/appcast.xml
#   RELEASE_TAG             tag the appcast points at (default: v$VERSION)
#
# Writes signed/notarized/appcast/version/build to $GITHUB_OUTPUT when that is set.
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
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
# A key piped through `gh variable set` may carry a trailing newline; Sparkle needs bare base64.
SPARKLE_PUBLIC_ED_KEY="$(printf '%s' "${SPARKLE_PUBLIC_ED_KEY:-}" | tr -d '[:space:]')"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  developer_id=false
  sign_args=(--force --sign -)
else
  developer_id=true
  sign_args=(--force --sign "$SIGN_IDENTITY" --timestamp)
fi
[[ -n "${SIGN_KEYCHAIN:-}" ]] && sign_args+=(--keychain "$SIGN_KEYCHAIN")

echo "Almanac $VERSION (CFBundleShortVersionString $MARKETING_VERSION, build $BUILD)"
echo "Signing identity: $SIGN_IDENTITY"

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
  MARKETING_VERSION="$MARKETING_VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD" \
  SPARKLE_PUBLIC_ED_KEY="${SPARKLE_PUBLIC_ED_KEY:-}" \
  build

mkdir -p "$DIST"
rm -rf "$APP" "$DMG" "$DMG.sha256" "$DIST/appcast.xml" "$DIST/dmg-root"
ditto "$DERIVED/Build/Products/Release/$APP_NAME.app" "$APP"

# --- Sign inside-out -------------------------------------------------------------------------

# Hardened runtime only with a real identity (notarization needs it). An ad-hoc app with the
# hardened runtime can't load ad-hoc signed frameworks like Sparkle: library validation treats
# each ad-hoc signature as a different team and dyld refuses to launch the app.
runtime_args=()
[[ "$developer_id" == true ]] && runtime_args=(--options runtime)
sign() { codesign "${sign_args[@]}" ${runtime_args[@]+"${runtime_args[@]}"} "$@"; }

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
codesign --display --verbose=2 "$APP" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier|Timestamp|Runtime Version)=' || true
if [[ -n "${APPLE_TEAM_ID:-}" && "$developer_id" == true ]]; then
  team=$(codesign --display --verbose=2 "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  [[ "$team" == "$APPLE_TEAM_ID" ]] || die "signed with Team ID '$team', expected '$APPLE_TEAM_ID'"
fi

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

if [[ "$developer_id" == true ]]; then
  codesign "${sign_args[@]}" "$DMG"
  codesign --verify --strict --verbose=2 "$DMG"
fi

# --- Notarize --------------------------------------------------------------------------------

notarized=false
if [[ -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER_ID:-}" && -n "${NOTARY_KEY_PATH:-}" ]]; then
  if [[ "$developer_id" != true ]]; then
    echo "warning: notary credentials are set but SIGN_IDENTITY isn't; ad-hoc builds can't be notarized" >&2
  else
    [[ -f "$NOTARY_KEY_PATH" ]] || die "NOTARY_KEY_PATH doesn't point at a file"
    notary_auth=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
    step "Notarizing (this usually takes a few minutes)"
    result=$(xcrun notarytool submit "$DMG" "${notary_auth[@]}" --wait --output-format json) || true
    echo "$result"
    submission_id=$(printf '%s' "$result" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null || true)
    status=$(printf '%s' "$result" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' 2>/dev/null || true)
    if [[ "$status" != "Accepted" ]]; then
      if [[ -n "$submission_id" ]]; then
        echo "Notarization log:"
        xcrun notarytool log "$submission_id" "${notary_auth[@]}" || true
      fi
      die "notarization failed (status: ${status:-unknown})"
    fi
    step "Stapling"
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
    notarized=true
  fi
fi

# --- Checksum and appcast --------------------------------------------------------------------

(cd "$DIST" && shasum -a 256 "$APP_NAME.dmg" >"$APP_NAME.dmg.sha256")

appcast=false
if [[ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]]; then
  if [[ -z "${SPARKLE_PUBLIC_ED_KEY:-}" ]]; then
    echo "warning: SPARKLE_ED_PRIVATE_KEY is set but SPARKLE_PUBLIC_ED_KEY isn't; this build won't check for updates" >&2
  fi
  step "Writing $DIST/appcast.xml"
  VERSION="$VERSION" BUILD="$BUILD" RELEASE_TAG="$RELEASE_TAG" DERIVED="$DERIVED" \
    bash Scripts/make-appcast.sh "$DMG" "$DIST/appcast.xml"
  appcast=true
else
  echo "warning: SPARKLE_ED_PRIVATE_KEY not set; skipping appcast.xml (no Sparkle update for this release)" >&2
fi

# --- Summary ---------------------------------------------------------------------------------

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "version=$VERSION"
    echo "build=$BUILD"
    echo "signed=$developer_id"
    echo "notarized=$notarized"
    echo "appcast=$appcast"
  } >>"$GITHUB_OUTPUT"
fi

echo
echo "================================================================"
echo " $DMG  —  Almanac $VERSION (build $BUILD)"
if [[ "$developer_id" == true ]]; then
  echo " Signed:     Developer ID ($SIGN_IDENTITY)"
else
  echo " Signed:     UNSIGNED/AD-HOC — not notarized"
fi
if [[ "$notarized" == true ]]; then
  echo " Notarized:  yes, ticket stapled"
else
  echo " Notarized:  NO — Gatekeeper will block the first open"
fi
echo " Appcast:    $([[ "$appcast" == true ]] && echo "$DIST/appcast.xml" || echo "none")"
echo " SHA-256:    $(cut -d' ' -f1 "$DMG.sha256")"
echo "================================================================"
