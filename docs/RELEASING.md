# Releasing Almanac

Releases are built by `.github/workflows/release.yml` and published to GitHub Releases. There's no
Apple Developer account: the app is **ad-hoc signed** (`codesign --sign -`) and **not notarized**, so
macOS asks people to confirm the first time they open it. Those first-launch steps live in the
[README](../README.md#opening-almanac-the-first-time), and each release's notes repeat them.

The DMG always has the same download link:

**https://github.com/MaxMusing/almanac/releases/latest/download/Almanac.dmg**

It only works for the public once the repository is public. Each release also gets
`Almanac.dmg.sha256` and the Sparkle `appcast.xml`.

## Cut a release

1. Set `MARKETING_VERSION` in `project.yml` if you want local builds to show the new version (optional;
   release builds take the version from the tag).
2. Tag and push:

   ```bash
   git tag v0.1.0 && git push origin v0.1.0
   ```

The workflow runs `make bootstrap` and `make test`, then `Scripts/release.sh`, which builds Release
for arm64, ad-hoc signs it inside-out, makes `Almanac.dmg`, and writes the checksum and appcast. It
then runs `gh release create` with generated notes. If the release already exists (say, a rerun),
the workflow replaces its files instead.

- Version: `v0.1.0` → `0.1.0`. The build number (`CFBundleVersion`, which Sparkle compares) is the
  commit count, so it only goes up.
- **Prereleases:** any tag with a dash, e.g. `git tag v0.2.0-rc1 && git push origin v0.2.0-rc1`.
  It's published with `--prerelease --latest=false`, so `/latest` and auto-updates skip it. The app
  shows `0.2.0`.
- **"Latest":** app releases are created with `--latest`, so `/releases/latest/download/Almanac.dmg`
  always points at the newest app. Any other release in this repo, such as map packs (`maps-*` tags),
  must be created with `gh release create … --latest=false` (or as a prerelease) so it never becomes
  "latest" and breaks the download link.
- **Dry run:** Actions → Release → Run workflow (Dry run is on by default). It builds the DMG and
  attaches it to the run as an artifact; nothing is published. To publish by hand instead of pushing
  a tag, pick an existing `v*` tag under "Use workflow from" and turn Dry run off.

A published release needs `SPARKLE_PRIVATE_KEY`: without it there's no `appcast.xml` and installed
copies would never hear about the update, so the job fails early. A dry run only warns.

Locally, `make release` (or `make release VERSION=0.1.0`) builds the same ad-hoc signed
`dist/Almanac.dmg`; set `SPARKLE_PRIVATE_KEY` to also write `dist/appcast.xml`. The DMG's Finder
window is described in [The DMG window](#the-dmg-window).

### Why the hardened runtime is off

An ad-hoc signed app with the hardened runtime can't load the ad-hoc signed Sparkle framework:
library validation treats each ad-hoc signature as a different team, and the app crashes at launch.
Notarization is what needs the hardened runtime, so without it there's no reason to turn it on.

## The DMG window

`Almanac.dmg` opens as a fixed 660×400 Finder window: Almanac on the left, an arrow, and an
Applications link on the right, on a warm graphite background with "Drag Almanac to
Applications". The pieces:

- `Scripts/dmg-background.py` draws `Support/dmg/background.png` and `background@2x.png` (Pillow;
  `make dmg-background`). Commit the PNGs. `release.sh` joins them into one multi-resolution TIFF
  with `tiffutil -cathidpicheck` so Finder uses the 2x image on Retina screens.
- `Scripts/dmg-settings.py` is the [dmgbuild](https://github.com/dmgbuild/dmgbuild) layout: window
  size, icon positions and size, no toolbar, sidebar or status bar, the app icon as the volume icon.
  Its window size and icon positions must match the background script. `window_rect` is the whole
  window frame, so its height adds Finder's ~28 pt title bar to the 400 pt art.
- dmgbuild writes the window's `.DS_Store` itself, with no Finder or AppleScript, so it behaves the
  same locally and on CI runners. It's pinned with hashes in `Scripts/dmg-requirements.txt` and
  installed into `build/dmgbuild-venv` on first use; it needs Python 3.11+ (`brew install
  python@3.13`; macOS's own `python3` is too old).

The background is a mid-tone on purpose: Finder draws icon labels in black in light mode and white
in dark mode, but the picture doesn't change, so its luminance sits between the two and both get
about 4.5:1 contrast.

If dmgbuild can't be installed or fails three times, `release.sh` falls back to the old plain DMG
(same contents, default Finder window) and prints a loud warning (a `::warning` annotation in
Actions) rather than failing the release. `DMG_LAYOUT=plain` forces the plain DMG. Either way it's
a compressed UDZO image.

To preview the window without a release, eject any mounted Almanac volume (a second one mounts as
"Almanac 1" and loses its background), then:

```bash
make dmg                                   # packages the Debug build (make build first)
make dmg APP=dist/Almanac.app              # or any Almanac.app
```

That's `Scripts/release.sh --dmg-only <app>`: it writes `dist/preview/Almanac.dmg` and opens it.
Check it in both light and dark mode. Finder caches a volume's window, so if a change doesn't
show, eject, rebuild and open again.

Where Finder can't be screen-captured, `Scripts/dmg-preview.py --app-icon <png> [--folder-icon
<png>]` composites a static picture of the window (title bar, background, icons and labels at the
`dmg-settings.py` positions) in light and dark label colours into `dist/preview/`.

## Sparkle updates

Updates are signed with an EdDSA key, independent of code signing. Sparkle installs an update when
its EdDSA signature matches the public key in the installed app (`SPARKLE_PUBLIC_ED_KEY` in
`project.yml`) and the new app has a valid code signature; an ad-hoc signature is fine. Since the
update is installed by the app itself, macOS doesn't ask again.

Release builds check for updates automatically in the background, once a day; people can turn that
off in Settings › Updates, and **Check for Updates…** (in the app menu, and in Settings › Updates)
checks right away; Settings › Updates shows the version and build and what the last check found. A check
contacts `github.com` for the appcast and, for an update, downloads the DMG from GitHub's file server,
`release-assets.githubusercontent.com`. Nothing is installed without the user. Debug builds
(`make build`) never check for updates: **Check for Updates…** is there but disabled, and Settings ›
Updates says updates are only available in release builds. Forks can blank
`SPARKLE_PUBLIC_ED_KEY` to turn updates off in release builds too.

## The one secret: `SPARKLE_PRIVATE_KEY`

It's already set on the repository (check with `gh secret list -R MaxMusing/almanac`). The key pair
lives in Max's login keychain. To set it again, export the private key into a fresh temporary folder,
upload it, and delete the folder, so it's never printed or left on disk. Sparkle's tools are in the
package artifacts after any build (`make build`); from the repo root:

```bash
SPARKLE_BIN=build/SourcePackages/artifacts/sparkle/Sparkle/bin
dir=$(mktemp -d)
"$SPARKLE_BIN/generate_keys" -x "$dir/key" &&
  gh secret set SPARKLE_PRIVATE_KEY -R MaxMusing/almanac < "$dir/key"
rm -rf "$dir"
```

`generate_keys -x` refuses to write to a path that already exists, which is why it gets a new file in
a fresh folder (and why `/dev/stdout` doesn't work).

Only one step of a release ever sees the key. The workflow passes it to `Scripts/release.sh`, which
copies it into an unexported shell variable and removes it from the environment as its first
action, so xcodebuild, SwiftPM plugins, Homebrew, pip and dmgbuild don't inherit it. It's handed
back only to `Scripts/make-appcast.sh`, which pipes it to Sparkle's `sign_update` on stdin; it's
never printed or written to disk.

Back up the private key (it stays in your login keychain; `generate_keys -x` exports it again).
If it's lost, installed copies can't verify new updates and people have to download the DMG again.
