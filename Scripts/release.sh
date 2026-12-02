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
#   SPARKLE_PRIVATE_KEY     signs the DMG for Sparkle and writes dist/appcast.xml (only
#                           make-appcast.sh sees it; see below)
#   RELEASE_TAG             tag the appcast points at (default: v$VERSION)
#
#   DMG_LAYOUT              plain: skip the custom Finder window and make a plain DMG
#
# Writes version/build/appcast/dmg_layout to $GITHUB_OUTPUT when that is set.
#
#   Scripts/release.sh --dmg-only <Almanac.app>
#
# only packages an existing app into dist/preview/Almanac.dmg (no build, signing or appcast), to
# preview the DMG window: `make dmg`.

# The Sparkle private key comes in through the environment, but nothing except make-appcast.sh
# needs it. Move it into a plain shell variable that isn't exported (`declare +x` also drops the
# export flag in case the caller's environment already had a `sparkle_key`), and remove it from
# the environment, so xcodebuild, SwiftPM plugins, brew, pip and dmgbuild never see it. It's handed
# to make-appcast.sh alone, as a one-command assignment. Never echo it, and never `set -x` here.
# There's no test harness for the scripts (the release needs macOS, Xcode and the key); to check by
# hand, run `env | grep -c SPARKLE_PRIVATE_KEY` from any step below: it prints 0.
declare +x sparkle_key="${SPARKLE_PRIVATE_KEY:-}"
unset SPARKLE_PRIVATE_KEY

set -euo pipefail
invoked_from=$PWD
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
warn() {
  printf 'warning: %s\n' "$*" >&2
  [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::warning title=Almanac.dmg::$*"
  return 0
}

# --- DMG helpers -----------------------------------------------------------------------------

# The DMG opens as a fixed 660×400 Finder window: background art from Scripts/dmg-background.py,
# Almanac on the left, an Applications link on the right, 128 pt icons, no toolbar or sidebar.
# dmgbuild (Scripts/dmg-settings.py) writes that layout's .DS_Store directly, without Finder or
# AppleScript, so it works the same on CI runners with nobody logged in. If it can't run or keeps
# failing, make_dmg falls back to the plain hdiutil DMG: it still installs fine, it's just plainer.

DMG_FORMAT=UDZO
DMG_VENV="$DERIVED/dmgbuild-venv"
DMG_REQUIREMENTS=Scripts/dmg-requirements.txt
dmg_layout=custom

# A Python 3.11+ (dmgbuild's minimum; macOS's own /usr/bin/python3 is older).
dmg_python() {
  local py candidates=(python3.14 python3.13 python3.12 python3.11 python3)
  command -v brew >/dev/null && candidates+=("$(brew --prefix)/bin/python3")
  for py in "${candidates[@]}"; do
    command -v "$py" >/dev/null || continue
    "$py" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null && {
      command -v "$py"
      return 0
    }
  done
  return 1
}

# dmgbuild in build/dmgbuild-venv, pinned with hashes; reinstalled when the requirements change.
dmgbuild_ready() {
  local py
  if [[ -x "$DMG_VENV/bin/dmgbuild" ]] && cmp -s "$DMG_REQUIREMENTS" "$DMG_VENV/requirements.txt"; then
    return 0
  fi
  py=$(dmg_python) || {
    echo "No Python 3.11 or later for dmgbuild (brew install python@3.13)." >&2
    return 1
  }
  echo "Installing dmgbuild into $DMG_VENV ($("$py" --version))"
  rm -rf "$DMG_VENV"
  "$py" -m venv "$DMG_VENV" &&
    "$DMG_VENV/bin/python" -m pip install --quiet --disable-pip-version-check \
      --require-hashes --only-binary :all: -r "$DMG_REQUIREMENTS" &&
    cp "$DMG_REQUIREMENTS" "$DMG_VENV/requirements.txt"
}

# The custom window. Returns non-zero (after a few attempts) instead of exiting.
custom_dmg() {
  local app=$1 dmg=$2 tmp icon attempt
  local args=()
  dmgbuild_ready || return 1
  tmp=$(mktemp -d)
  # One multi-resolution TIFF: Finder picks the 2x image on Retina screens.
  if ! tiffutil -cathidpicheck Support/dmg/background.png Support/dmg/background@2x.png \
    -out "$tmp/background.tiff"; then
    rm -rf "$tmp"
    return 1
  fi
  args=(-D "app=$app" -D "background=$tmp/background.tiff" -D "format=$DMG_FORMAT")
  icon="$app/Contents/Resources/AppIcon.icns"
  [[ -f "$icon" ]] && args+=(-D "icon=$icon")
  for attempt in 1 2 3; do
    rm -f "$dmg"
    if "$DMG_VENV/bin/dmgbuild" --no-hidpi -s Scripts/dmg-settings.py "${args[@]}" \
      "$APP_NAME" "$dmg"; then
      rm -rf "$tmp"
      return 0
    fi
    echo "dmgbuild failed (attempt $attempt)" >&2
    sleep $((attempt * 5))
  done
  rm -rf "$tmp"
  return 1
}

# The plain DMG: Almanac.app and an Applications link in a default Finder window.
plain_dmg() {
  local app=$1 dmg=$2 attempt
  local stage
  stage="$(dirname "$dmg")/dmg-root"
  rm -rf "$stage"
  mkdir -p "$stage"
  ditto "$app" "$stage/$APP_NAME.app"
  ln -s /Applications "$stage/Applications"
  # hdiutil occasionally fails with "Resource busy" on CI runners; retry a few times.
  for attempt in 1 2 3 4 5; do
    if hdiutil create -volname "$APP_NAME" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$dmg"; then
      break
    fi
    [[ $attempt -lt 5 ]] || die "hdiutil create failed"
    echo "hdiutil failed (attempt $attempt); retrying…"
    sleep $((attempt * 5))
  done
  rm -rf "$stage"
}

make_dmg() {
  local app=$1 dmg=$2
  mkdir -p "$(dirname "$dmg")"
  rm -f "$dmg"
  if [[ "${DMG_LAYOUT:-}" == plain ]]; then
    dmg_layout=plain
  elif custom_dmg "$app" "$dmg"; then
    dmg_layout=custom
  else
    dmg_layout=plain
    printf '\n%s\n' "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" >&2
    warn "The custom DMG window (dmgbuild) failed; making a PLAIN DMG instead. It installs fine, but has no background or icon layout. See the dmgbuild output above."
    printf '%s\n\n' "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" >&2
  fi
  [[ "$dmg_layout" == plain ]] && plain_dmg "$app" "$dmg"
  # Still compressed, still small?
  hdiutil imageinfo "$dmg" | grep -E '^Format:' || true
  du -h "$dmg" | cut -f1 | sed 's/^/Size: /'
}

if [[ "${1:-}" == --dmg-only ]]; then
  preview_app="${2:-}"
  [[ -z "$preview_app" || "$preview_app" == /* ]] || preview_app="$invoked_from/$preview_app"
  [[ -d "$preview_app" ]] || die "usage: Scripts/release.sh --dmg-only <path to Almanac.app>"
  step "Creating $DIST/preview/$APP_NAME.dmg from $preview_app"
  make_dmg "${preview_app%/}" "$DIST/preview/$APP_NAME.dmg"
  echo "Window layout: $dmg_layout. Open it: open $DIST/preview/$APP_NAME.dmg"
  exit 0
fi
[[ $# -eq 0 ]] || die "unknown argument: $1 (Scripts/release.sh [--dmg-only <Almanac.app>])"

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
# Build exactly the Swift package versions committed in Package.resolved.
bash Scripts/sync-package-resolved.sh
xcodebuild \
  -project "$APP_NAME.xcodeproj" \
  -scheme "$APP_NAME" \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  -destination 'platform=macOS,arch=arm64' \
  -skipMacroValidation \
  -skipPackagePluginValidation \
  -onlyUsePackageVersionsFromResolvedFile \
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
make_dmg "$APP" "$DMG"

# --- Checksum and appcast --------------------------------------------------------------------

(cd "$DIST" && shasum -a 256 "$APP_NAME.dmg" >"$APP_NAME.dmg.sha256")

appcast=false
if [[ -n "$sparkle_key" ]]; then
  step "Writing $DIST/appcast.xml"
  SPARKLE_PRIVATE_KEY="$sparkle_key" \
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
    echo "dmg_layout=$dmg_layout"
  } >>"$GITHUB_OUTPUT"
fi

echo
echo "================================================================"
echo " $DMG  —  Almanac $VERSION (build $BUILD)"
echo " Signed:     Ad-hoc signed (not notarized by Apple)"
echo " Window:     $([[ "$dmg_layout" == custom ]] && echo "custom layout" || echo "PLAIN (custom layout failed or was skipped)")"
echo " Appcast:    $([[ "$appcast" == true ]] && echo "$DIST/appcast.xml" || echo "none")"
echo " SHA-256:    $(cut -d' ' -f1 "$DMG.sha256")"
echo "================================================================"
