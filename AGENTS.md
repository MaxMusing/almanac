# Almanac — agent notes

Offline AI chat for Apple Silicon Macs. SwiftUI + MLX + Kiwix ZIM library.

## Commands

```bash
make bootstrap      # Xcode/Metal check, brew deps, CoreKiwix, fixtures
make gen            # project.yml → Almanac.xcodeproj
make build          # Debug .app
make run            # build + launch
make test           # unit tests
make test-e2e       # tiny model + Ray Charles mini ZIM (needs fixtures)
make lint           # swift-format --lint + design and accessibility rules
make catalog-check  # validate catalog/catalog.json
make update-packages # re-resolve Swift packages into Package.resolved
make release VERSION=0.1.0   # dist/Almanac.dmg — see docs/RELEASING.md
```

## Layout

- `Almanac/` — app sources
- `catalog/catalog.json` — pinned models + library items (edit by hand)
- `Vendor/CoreKiwix.xcframework` — fetched by bootstrap (gitignored)
- `fixtures/` — small ZIMs for tests
- Bundle ID: `io.github.maxmusing.almanac`
- License: GPL-3.0

## Rules

- Never open the Xcode GUI; always `xcodegen` + `xcodebuild`.
- Swift package versions are pinned in the root `Package.resolved`; builds use only those. Never hand-edit it or let Xcode re-resolve; change versions with `make update-packages`, review the diff, run tests.
- Apple Silicon only, 16 GB minimum.
- Internal disk only: `~/Library/Application Support/Almanac`. The narrow exceptions are Almanac drives: **Copy Almanac to a drive** writes a Library export to a drive the user chooses and **Install from a drive** reads one (`Almanac/Drive/`, see docs/DEVELOPMENT.md › Almanac drives). The data folder itself never moves off the internal disk. Tests use temporary folders and faked volumes, never real drives.
- UI terms: Library, Update, Ask anything. No model knobs.
- Do not download full English Wikipedia (50–127 GB) or the big Know-how collections (up to 13 GB) while testing; use `wikipedia_en_100` or a small ZIM such as `sustainability.stackexchange.com_en_all`.
- Adding a model, Library collection or dependency means crediting it in `THIRD_PARTY_NOTICES.md` (see [docs/MAINTAINING.md](docs/MAINTAINING.md)).
