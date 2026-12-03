# Developing Almanac

Almanac is a native macOS app (SwiftUI, with AppKit where needed) for Apple Silicon Macs with 16 GB of memory or more. It runs a local MLX model and answers from an offline **Library** of Kiwix ZIM files (Wikipedia and more), with citation chips that open a reader panel.

- Bundle ID: `io.github.maxmusing.almanac`
- License: [GPL-3.0](../LICENSE) (required by libkiwix)
- Releases: cut with `make release`; ad-hoc signing and Sparkle updates are covered in [RELEASING.md](RELEASING.md).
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
  downloads/          # unfinished Library files and active.json (what to resume)
  data/threads.sqlite
```

### How downloads work

Every download (models, Library files, map packs) goes through `DownloadManager`:

- Each file is fetched into `<file>.partial` with a small `<file>.partial.json` beside it (URL, size, SHA-256, ETag). Pausing, quitting, a crash or a restart keeps both, and the next run asks for the rest with `Range: bytes=N-`. A server that ignores the range (200), or a file that changed (different total size, or `If-Range` failing when there is no hash), starts that file over from zero.
- Files with a SHA-256 (every model file in the catalog, and Library files, whose hash comes from Kiwix's `.meta4` or `.sha256`) are hashed in chunks after downloading. A mismatch deletes the file and shows "The download was damaged. Try again."
- `downloads/active.json` lists unfinished downloads. On launch they show as paused; the ones the user didn't pause carry on by themselves.
- A lost connection shows "Waiting for connection" and carries on when it's back. The Mac stays awake while anything downloads.
- The sidebar and Settings › Library show downloads per model or Library item (`ItemDownload`, built by `DownloadActivity`): an item made of several files is one row with one progress over all of them ("File 3 of 12" in Settings), one time left, one Pause, Resume and Cancel, and, when a file fails, the item as failed with Retry.
- `DownloadActivity` watches every download (it only reads `DownloadManager.groups`) and learns the speed this Mac usually gets (`MeasuredSpeed`, a slow moving average of the live speed `DownloadETA` measures), kept in `preferences.json` (`downloadSpeed`). Onboarding's recommended Library and Customize total say how long the download takes at that speed ("about 3 hours"); before Almanac has watched something download for 10 seconds they say nothing about time.
- Newer editions of Library files on the Mac ("Update Library automatically") download the same way, beside the file in use, and replace it once verified and open: see [MAINTAINING.md](MAINTAINING.md#updating-editions).
- Onboarding's downloads run one at a time in priority order, the model first (`LibraryQueue`, driven by `AppState`): the next starts when one finishes or fails. The ones not yet finished are kept in `preferences.json` (`pendingLibrary`) and carry on after a relaunch. A paused one holds the rest until it's resumed; cancelling one drops it.

### Model memory

A model can be picked only if its weights fit in three quarters of the Mac's memory (`ModelFit`); bigger ones crash inside MLX. That puts Qwen3.5 9B at 8 GB (below Almanac's 16 GB floor), Gemma 4 26B A4B (retired) at 24 GB, Qwen3.6 35B-A3B at 32 GB and Qwen3.5 122B-A10B at 96 GB. Which model Almanac suggests for each Mac is in [MAINTAINING.md](MAINTAINING.md#memory-tiers). A catalog model can override this with `minMemoryGB`.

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
| `make catalog-check` | Validate `catalog/catalog.json` (`--offline` in `make test`, with the checker's own tests in `Scripts/test_catalog_check.py`) |
| `make update-packages` | Resolve Swift packages to the newest versions `project.yml` allows and write them to `Package.resolved` (see [MAINTAINING.md](MAINTAINING.md#swift-packages)) |
| `make update-maps` | Build the map packs with go-pmtiles, host them on the `maps-*` release and pin them in the catalog (`ARGS="--dry-run"`; see `Scripts/update-maps.sh`) |
| `make release VERSION=0.1.0` | `dist/Almanac.dmg` (see [RELEASING.md](RELEASING.md)) |

Swift package versions are pinned in `Package.resolved` at the repository root. `make gen` copies it into the generated project, and builds use exactly those versions (`-onlyUsePackageVersionsFromResolvedFile`). To move to newer ones, run `make update-packages`, review the diff and run the tests: [MAINTAINING.md](MAINTAINING.md#swift-packages).

## Architecture (v1)

- **UI:** SwiftUI + AppKit where needed; native SF Symbols. One window: Settings, About and Acknowledgements are a dialog inside it (`Almanac/Settings/SettingsDialog.swift`), not windows of their own.
- **Inference:** `InferenceEngine` protocol → `MLXEngine` (mlx-swift-lm) or `MockEngine`
- **Library:** libzim via `CoreKiwix.xcframework` + thin ObjC++ bridge; Xapian full-text search inside each ZIM. Any ZIM file can be added from Settings › Library.
  - **Search across archives:** `LibraryReader` searches up to `ArchiveFanOut.maxWidth` (6) archives at once, never more than the Mac's active cores, so a query costs about its slowest archives rather than the sum of all of them. More would only add disk and memory contention while the model runs. Results land in a slot per archive and are merged in `archiveIDs` order, so `LibraryQuery.merge` breaks ties exactly as a one-at-a-time search would (`LibraryFanOutTests` checks this on the fixture opened 12 times). libzim throws when one archive is searched from two threads at once, so the bridge makes each archive's searches take turns. A cancelled search (a query typed over) skips the archives it hasn't started.
- **Maps:** MapLibre GL with Protomaps PMTiles packs
- **Storage:** GRDB / SQLite for threads and memory facts
- **Catalog:** hand-edited `catalog/catalog.json` (models pinned to Hugging Face revisions, including config, tokenizer and chat template files)

## Citation check

Practical questions (burn first aid, CPR, choking, safe drinking water, when World War II ended, a sprained ankle, heat stroke, hypothermia, bleeding) must be answered from the Library, with inline `[n]` markers and source chips. `Scripts/agent_eval_citations.json` runs them through the real app and installed model, and `Scripts/agent_eval_cited.py` checks each answer: whether it searched, how many chips it got, and PASS when it has at least one chip and one inline marker. It exits 1 if any question fails. Its `article` column says whether a chip is one of the articles the question lists under `expect`; that column is for information only, because what a Library holds varies.

```bash
make build
EVAL_QUESTIONS=Scripts/agent_eval_citations.json Scripts/agent-eval.sh /tmp/eval-cited
Scripts/agent_eval_cited.py /tmp/eval-cited
Scripts/agent_eval_summary.py /tmp/eval-cited   # timings, queries and dropped citations
```

The Library this was tuned on is Top 100 articles, WikiMed mini, Wikivoyage and iFixit. For the general question set, and for comparing models, see [MAINTAINING.md](MAINTAINING.md#evaluating).

## Screenshots

`Scripts/ui-tour.sh <out-dir>` snapshots every screen of the real app window in light and dark, on a throwaway data root that links to your real models and Library. Add `--e2e "question"` for a real model answer. The images in `docs/images/` were made this way.

## CI

GitHub Actions (`.github/workflows/ci.yml`) builds, tests and lints on every push, on a hosted macOS 27 runner with Xcode 27.2.

## Notes

- External drives are out of scope for v1; storage is internal disk only.
- Contributor and agent rules live in [AGENTS.md](../AGENTS.md).
