# Almanac

**Ask anything, no internet needed.**

Almanac is a free, open-source macOS chat app (Apple Silicon, 16 GB+). It runs a local MLX model and answers from an offline **Library** of Kiwix ZIM files (Wikipedia and more), with citation chips that open a reader panel.

- Bundle ID: `io.github.maxmusing.almanac`
- License: [GPL-3.0](LICENSE) (required by libkiwix)
- Download page: [GitHub Releases](https://github.com/MaxMusing/almanac/releases)

## Requirements

- Apple Silicon Mac with **16 GB** memory or more
- macOS 14+
- Xcode (for the Metal toolchain MLX needs) — the GUI is never required
- Homebrew (for `xcodegen`, `swift-format`)

## Quick start

```bash
git clone https://github.com/MaxMusing/almanac.git
cd almanac
make bootstrap   # Metal check, brew deps, CoreKiwix, tiny ZIM fixture
make run         # generate project, build Debug, launch
```

On first launch, pick a model and a Library option. Prefer **Wikipedia 100 (for testing)** (~350 MB) while trying the app — do **not** download full English Wikipedia (50–127 GB) unless you mean to.

Downloads land in:

```text
~/Library/Application Support/Almanac/
  models/<id>@<rev>/
  library/*.zim
  data/threads.sqlite
```

## Make targets

| Target | What it does |
|--------|----------------|
| `make bootstrap` | Xcode/Metal, Homebrew, CoreKiwix, fixtures |
| `make gen` | `project.yml` → `Almanac.xcodeproj` |
| `make build` | Debug `.app` via `xcodebuild` |
| `make run` | Build + open |
| `make test` | Unit tests (includes ZIM search fixture) |
| `make lint` | `swift-format` |
| `make catalog-check` | Validate `catalog/catalog.json` |
| `make release VERSION=0.1.0` | Unsigned local app (signing/notarize stub) |

## Architecture (v1)

- **UI:** SwiftUI + AppKit where needed
- **Inference:** `InferenceEngine` protocol → `MLXEngine` (mlx-swift-lm) or `MockEngine`
- **Library:** libzim via `CoreKiwix.xcframework` + thin ObjC++ bridge; Xapian full-text search inside each ZIM
- **Storage:** GRDB / SQLite for threads and memory facts
- **Catalog:** hand-edited `catalog/catalog.json` (models pinned to HF revisions)

## Screenshots

See `~/Developer/almanac-notes/screenshots/` on Max’s machine (generated with `Almanac --screenshots <dir>`).

## Notes

- Signing and Sparkle are stubbed until a Developer ID certificate is available.
- External drives are out of scope for v1; storage is internal disk only.

## Credits

- Icons: [Phosphor Icons](https://phosphoricons.com) (MIT), bundled as vector template assets by `Scripts/phosphor-icons.sh`.
