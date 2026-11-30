#!/bin/bash
# Writes a one-item Sparkle appcast for a release DMG. Called by Scripts/release.sh.
#
#   Scripts/make-appcast.sh dist/Almanac.dmg dist/appcast.xml
#
# Env: VERSION (0.1.0 or 0.1.0-rc1), BUILD (CFBundleVersion), RELEASE_TAG (default v$VERSION),
# SPARKLE_ED_PRIVATE_KEY (read via stdin by sign_update, never written to disk),
# MIN_SYSTEM_VERSION (default 14.0), SIGN_UPDATE (path to Sparkle's sign_update; default: found
# in the Sparkle package artifacts under $DERIVED/SourcePackages).
set -euo pipefail
cd "$(dirname "$0")/.."

REPO_URL=https://github.com/MaxMusing/almanac

dmg="${1:?usage: make-appcast.sh <dmg> <appcast.xml>}"
out="${2:?usage: make-appcast.sh <dmg> <appcast.xml>}"
: "${VERSION:?VERSION is required}"
: "${BUILD:?BUILD is required}"
: "${SPARKLE_ED_PRIVATE_KEY:?SPARKLE_ED_PRIVATE_KEY is required}"
RELEASE_TAG="${RELEASE_TAG:-v$VERSION}"
MIN_SYSTEM_VERSION="${MIN_SYSTEM_VERSION:-14.0}"
DERIVED="${DERIVED:-build}"

# Everything below goes into XML unescaped, so allow only plain version/tag characters.
for value in "$VERSION" "$BUILD" "$RELEASE_TAG" "$MIN_SYSTEM_VERSION"; do
  [[ "$value" =~ ^[0-9A-Za-z.+-]+$ ]] || {
    echo "error: unexpected characters in '$value'" >&2
    exit 1
  }
done

sign_update="${SIGN_UPDATE:-}"
if [[ -z "$sign_update" ]]; then
  sign_update=$(find "$DERIVED/SourcePackages/artifacts" -type f -name sign_update -path '*/bin/*' -not -path '*old_dsa*' 2>/dev/null | head -n 1)
fi
[[ -n "$sign_update" && -x "$sign_update" ]] || {
  echo "error: Sparkle's sign_update not found; build the app first or set SIGN_UPDATE" >&2
  exit 1
}

# Prints: sparkle:edSignature="…" length="…"
attributes=$(printf '%s\n' "$SPARKLE_ED_PRIVATE_KEY" | "$sign_update" --ed-key-file - "$dmg")
signature=$(printf '%s' "$attributes" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')
length=$(printf '%s' "$attributes" | sed -n 's/.*length="\([0-9]*\)".*/\1/p')
[[ -n "$signature" && -n "$length" ]] || {
  echo "error: sign_update didn't return a signature" >&2
  exit 1
}

pub_date=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')

cat >"$out" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Almanac</title>
    <link>$REPO_URL</link>
    <item>
      <title>Almanac $VERSION</title>
      <pubDate>$pub_date</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_SYSTEM_VERSION</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>$REPO_URL/releases/tag/$RELEASE_TAG</sparkle:fullReleaseNotesLink>
      <enclosure url="$REPO_URL/releases/download/$RELEASE_TAG/Almanac.dmg" length="$length" type="application/octet-stream" sparkle:edSignature="$signature"/>
    </item>
  </channel>
</rss>
EOF
echo "Wrote $out (Almanac $VERSION, build $BUILD)"
