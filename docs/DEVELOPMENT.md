# Developing Almanac

Almanac is a native macOS app (SwiftUI, with AppKit where needed) for Apple Silicon Macs with 16 GB of memory or more. It runs a local MLX model and answers from an offline **Library** of Kiwix ZIM files (Wikipedia and more), with citation chips that open a reader panel.

- Bundle ID: `io.github.maxmusing.almanac`
- License: [GPL-3.0](../LICENSE) (required by libkiwix)
- Releases: cut with `make release`; signing, notarization and Sparkle updates are covered in [RELEASING.md](RELEASING.md).
- Upkeep: new models, Library editions, maps and licenses are covered in [MAINTAINING.md](MAINTAINING.md).

## Requirements

- Apple Silicon Mac with **16 GB** memory or more
- macOS 14+ (deployment target)
- Xcode, for the Metal toolchain MLX needs. The GUI is never required.
- Homebrew, for `xcodegen` and `swift-format` (see `Brewfile`)

## Quick start

```bash
git clone https://github.com/MaxMusing/almanac.git
cd almanac
make bootstrap   # Metal check, brew deps, CoreKiwix, tiny ZIM fixture
make run         # generate project, build Debug, launch
```

On first launch, pick a model and a Library option. Prefer **Top 100 articles** (`wikipedia_en_100`, about 365 MB) while trying the app. Do **not** download full English Wikipedia (53–127 GB) unless you mean to.

Downloads land in:

```text
~/Library/Application Support/Almanac/
  models/<id>@<rev>/
  library/*.zim
  maps/*.pmtiles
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
| `make test-e2e` | End-to-end run with fixtures (optional) |
| `make lint` | `swift-format` (strict) + design and accessibility rules |
| `make format` | `swift-format` in place |
| `make catalog-check` | Validate `catalog/catalog.json` |
| `make release VERSION=0.1.0` | `dist/Almanac.dmg` (see [RELEASING.md](RELEASING.md)) |

## Architecture (v1)

- **UI:** SwiftUI + AppKit where needed; native SF Symbols
- **Inference:** `InferenceEngine` protocol → `MLXEngine` (mlx-swift-lm) or `MockEngine`
- **Library:** libzim via `CoreKiwix.xcframework` + thin ObjC++ bridge; Xapian full-text search inside each ZIM. Any ZIM file can be added from Settings → Library.
- **Maps:** MapLibre GL with Protomaps PMTiles packs
- **Storage:** GRDB / SQLite for threads and memory facts
- **Catalog:** hand-edited `catalog/catalog.json` (models pinned to Hugging Face revisions, including config, tokenizer and chat template files)

## Screenshots

`Scripts/ui-tour.sh <out-dir>` snapshots every screen of the real app window in light and dark, on a throwaway data root that links to your real models and Library. Add `--e2e "question"` for a real model answer. The images in `docs/images/` were made this way.

## CI

GitHub Actions (`.github/workflows/ci.yml`) builds, tests and lints on every push, on a hosted macOS 27 runner with Xcode 27.2.

## Notes

- External drives are out of scope for v1; storage is internal disk only.
- Contributor and agent rules live in [AGENTS.md](../AGENTS.md).
