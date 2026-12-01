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
`dist/Almanac.dmg`; set `SPARKLE_PRIVATE_KEY` to also write `dist/appcast.xml`.

### Why the hardened runtime is off

An ad-hoc signed app with the hardened runtime can't load the ad-hoc signed Sparkle framework:
library validation treats each ad-hoc signature as a different team, and the app crashes at launch.
Notarization is what needs the hardened runtime, so without it there's no reason to turn it on.

## Sparkle updates

Updates are signed with an EdDSA key, independent of code signing. Sparkle installs an update when
its EdDSA signature matches the public key in the installed app (`SPARKLE_PUBLIC_ED_KEY` in
`project.yml`) and the new app has a valid code signature; an ad-hoc signature is fine. Since the
update is installed by the app itself, macOS doesn't ask again.

Release builds check for updates automatically in the background, once a day; people can turn that
off in Settings → Library, and **Check for Updates…** in the app menu checks right away. A check
contacts `github.com` for the appcast and, for an update, downloads the DMG from GitHub's file server,
`release-assets.githubusercontent.com`. Nothing is installed without the user. Debug builds
(`make build`) never check for updates and don't show **Check for Updates…**; forks can blank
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

Back up the private key (it stays in your login keychain; `generate_keys -x` exports it again).
If it's lost, installed copies can't verify new updates and people have to download the DMG again.
