# Releasing Almanac

Releases are built by `.github/workflows/release.yml` and published to GitHub Releases.
The DMG always has the same download link:

**https://github.com/MaxMusing/almanac/releases/latest/download/Almanac.dmg**

(`/latest` skips prereleases. Other releases in this repo, such as map packs (`maps-*` tags), must be
created with `gh release create … --latest=false` so they never become "latest" and break this link;
app releases pass `--latest` explicitly. Each release also gets `Almanac.dmg.sha256`, plus `appcast.xml`
when Sparkle signing is set up.)

## Cut a release

1. Set `MARKETING_VERSION` in `project.yml` if you want local builds to show the new version (optional;
   release builds take the version from the tag).
2. Tag and push:

   ```bash
   git tag v0.1.0 && git push origin v0.1.0
   ```

The workflow runs `make bootstrap` and `make test`, then `Scripts/release.sh`, which builds Release
for arm64, signs, makes `Almanac.dmg`, notarizes and staples it, and writes the checksum and appcast.
It then runs `gh release create` with generated notes. If the release already exists (say, a rerun),
the workflow replaces its files instead.

- Version: `v0.1.0` → `0.1.0`. The build number (`CFBundleVersion`, which Sparkle compares) is the
  commit count, so it only goes up.
- **Prereleases:** any tag with a dash, e.g. `git tag v0.2.0-rc1 && git push origin v0.2.0-rc1`.
  It's marked as a prerelease, so `/latest` and auto-updates skip it. The app shows `0.2.0`.
- **Dry run:** Actions → Release → Run workflow (Dry run is on by default). It builds the DMG with
  whatever secrets exist and attaches it to the run as an artifact; nothing is published. To publish
  by hand instead of pushing a tag, pick an existing `v*` tag under "Use workflow from" and turn
  Dry run off.

Locally, `make release` (or `make release VERSION=0.1.0`) builds `dist/Almanac.dmg`. With nothing
set it's ad-hoc signed and not notarized. To sign locally, set `SIGN_IDENTITY` and, to notarize,
`NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` and `NOTARY_KEY_PATH`; see the comment at the top of
`Scripts/release.sh`.

## Until the one-time setup is done

Without a Developer ID certificate the workflow still publishes, but the DMG is ad-hoc signed and
**not notarized**. The run shows a warning, and the release notes start with instructions for
opening the app anyway (right-click → Open, or System Settings → Privacy & Security → Open Anyway).
Without the Sparkle private key there's no `appcast.xml`, so installed copies aren't offered the update.

## One-time setup

Run these on your Mac in the repo. Every value is read from a file or typed at a hidden prompt, so
nothing ends up in shell history or chat. Delete the exported files afterwards (or keep them in a
password manager); `.gitignore` already ignores `*.p12` and `Sparkle-Keys/`.

### 1. Developer ID Application certificate

Only the Account Holder can create one; on an Individual team that's you.

1. Xcode → Settings → Accounts → select the team (DM2QEBA7MD) → **Manage Certificates…** → **+** →
   **Developer ID Application**. (Or developer.apple.com → Certificates → **+** → Developer ID
   Application, with a CSR from Keychain Access.)
2. Keychain Access → login → My Certificates → right-click
   "Developer ID Application: Max Musing (DM2QEBA7MD)" → **Export…** → save as `cert.p12` with a
   strong password.
3. Upload:

   ```bash
   base64 -i cert.p12 | gh secret set MACOS_CERT_P12_BASE64 -R MaxMusing/almanac
   gh secret set MACOS_CERT_PASSWORD -R MaxMusing/almanac      # prompts; paste the .p12 password
   gh secret set APPLE_TEAM_ID -R MaxMusing/almanac            # prompts; type DM2QEBA7MD
   rm cert.p12
   ```

   `APPLE_TEAM_ID` is optional; when set, the workflow refuses to sign with any other team's identity.

### 2. App Store Connect API key (for notarization)

1. App Store Connect → Users and Access → Integrations → App Store Connect API → **Team Keys** → **+**.
   Name it "Almanac notarization", Access **Developer**.
2. Download `AuthKey_<KEYID>.p8` (it can only be downloaded once). Note the **Key ID** and the
   **Issuer ID** shown above the list.
3. Upload:

   ```bash
   base64 -i AuthKey_XXXXXXXXXX.p8 | gh secret set APPLE_NOTARY_KEY_P8_BASE64 -R MaxMusing/almanac
   gh secret set APPLE_NOTARY_KEY_ID -R MaxMusing/almanac      # prompts; the Key ID
   gh secret set APPLE_NOTARY_ISSUER_ID -R MaxMusing/almanac   # prompts; the Issuer ID
   ```

### 3. Sparkle update key

Updates are signed with an EdDSA key. The key pair already exists in Max's login keychain, and the
public half is committed in `project.yml` (`SPARKLE_PUBLIC_ED_KEY`), so the only step is to give the
workflow the private half. Sparkle's tools are in the package artifacts after any build
(`make build`); from the repo root:

```bash
SPARKLE_BIN=build/SourcePackages/artifacts/sparkle/Sparkle/bin
"$SPARKLE_BIN/generate_keys" -x /tmp/sparkle-key && gh secret set SPARKLE_PRIVATE_KEY -R MaxMusing/almanac < /tmp/sparkle-key && rm /tmp/sparkle-key
```

Back up the private key (it stays in your login keychain; `generate_keys -x` exports it again).
If it's lost, installed copies can't verify new updates and people have to download the DMG again.

Release builds check for updates automatically in the background, once a day; people can turn that
off in Settings → Library, and **Check for Updates…** in the app menu checks right away. A check
contacts github.com only: the appcast, and for an update the download, which GitHub redirects to its
release asset host. Nothing is installed without the user. Debug builds (`make build`) never check
for updates and don't show **Check for Updates…**; forks can blank `SPARKLE_PUBLIC_ED_KEY` to turn
updates off in release builds too.

### Secrets

| Name | Kind | What |
| --- | --- | --- |
| `MACOS_CERT_P12_BASE64` | secret | Developer ID Application certificate + key, `.p12`, base64 |
| `MACOS_CERT_PASSWORD` | secret | Password of that `.p12` |
| `APPLE_TEAM_ID` | secret (optional) | `DM2QEBA7MD`; checked against the signing identity |
| `APPLE_NOTARY_KEY_ID` | secret | App Store Connect API Key ID |
| `APPLE_NOTARY_ISSUER_ID` | secret | App Store Connect Issuer ID |
| `APPLE_NOTARY_KEY_P8_BASE64` | secret | The `AuthKey_*.p8`, base64 |
| `SPARKLE_PRIVATE_KEY` | secret | Sparkle EdDSA private key (`generate_keys -x`) |

Check with `gh secret list -R MaxMusing/almanac`, then do a dry run: the summary at the end of the
"Build, sign and package" step should say "Developer ID" and "Notarized: yes".
