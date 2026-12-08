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
  attachments/<thread id>/  # photos added to chats, 0700 (files 0600)
  my-files/           # Almanac's copies of the user's own files (My files), 0700
  cache/my-files-pages/  # pages of those PDFs drawn as JPEGs, 0700
  cache/places/       # place index per map pack (<pack id>.sqlite), 0700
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
- Onboarding's downloads run one at a time in priority order, the model first (`LibraryQueue`, driven by `AppState`): the next starts when one finishes or fails. The ones not yet finished are kept in `preferences.json` (`pendingLibrary`) and carry on after a relaunch. A paused one holds the rest until it's resumed; cancelling one drops it. The Map page's "Get maps for your area" puts its packs at the front of the same queue (`LibraryQueue.putFirst`), so they start at once, one after the other, beside anything already downloading.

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
- **My files:** the user's own documents in the Library, searched and cited like an archive. See [My files](#my-files) and [Photos and files in chat](#photos-and-files-in-chat).
- **Maps:** MapLibre GL with Protomaps PMTiles packs, on the Map page in the sidebar (`MapDestinationView`; which page shows is `MainNavigation`, and launch always opens on chat). Packs are downloaded and removed in Settings › Maps; with none on the Mac, the Map page offers the world map and the region `ContentSuggestion.mapRegion` suggests (`MapStarter`), as onboarding's recommended Library does. Search goes through a place index per pack (see [Map place index](#map-place-index) and [Map search](#map-search)).
- **Storage:** GRDB / SQLite for threads and memory facts
- **Catalog:** hand-edited `catalog/catalog.json` (models pinned to Hugging Face revisions, including config, tokenizer and chat template files)

## My files

People add their own documents on the Library page (**Add files…**, or drop them on the page); `MyFiles.add(urls:)` does the same for other callers. Everything is in `Almanac/Library/MyFiles/`.

- **Formats:** PDF (PDFKit), plain text (UTF-8, UTF-16 with a byte-order mark, else Latin-1), Markdown (markup stripped lightly), RTF and RTFD, Word `.docx` (the system's reader, with the type always given), HTML (`LibraryService.plainText(fromHTML:)`, never WebKit or the system's HTML importer, which can fetch remote resources) and EPUB (`EpubText`: a small zip reader over the Compression framework, stored and deflated entries, `container.xml` → package → spine → XHTML). A file whose contents don't match its extension (a `.pdf` that is text) is read as text if it looks like text, otherwise refused.
- **Importing** (`MyFileImporter`): symlinks and Finder aliases are followed to the real file, which is opened with `O_NOFOLLOW` and must be a regular file; its contents are copied to `my-files/<uuid>.<ext>` (0600) while hashing them. Folders, files over 500 MB, empty files and other kinds get one calm line each. The original is never read again and no bookmark to it is kept. A file with the same SHA-256 as one already there isn't added twice; the existing one is highlighted.
- **Caps:** 5,000 pages and 20 million characters per file, then a note on its row. Zip archives (EPUB, and Word documents before the system reads them) are limited to 10,000 entries, 1 GB declared in all, 64 MB per entry and 200× compression for entries over 1 MB, and entry names may not leave the archive.
- **Index:** the `my_files` migration adds `my_file` (title, original name, kind, size, SHA-256, pages, added, status, scanned, note) and `my_file_chunk`, FTS5 with Porter over unicode61, holding passages of about 1,500 characters cut on paragraph boundaries (hard-wrapped lines joined first) with their page. Files are read one at a time on a background task; a file left reading when Almanac quit is read again at launch, and copies without a row are deleted.
- **Scanned pages:** a PDF page with fewer than 20 letters and digits of its own is drawn at 2,000 pixels on its long side and read by Vision (`VNRecognizeTextRequest`, accurate, language correction, automatic language), offline; its passages are marked scanned. `MyFiles.pageImage(fileID:page:maxLongSide:)` draws a page as a JPEG in `cache/my-files-pages/`, and `MyFiles.modelPageImage(fileID:page:spec:)` one sized for the loaded model, so a model that reads images reads a scanned page itself ([Photos and files in chat](#photos-and-files-in-chat)).
- **Answers:** My files is one more source with the archive id `myfiles`; paths are `<fileID>#p<page>` for PDFs and `<fileID>#s<passage>` otherwise (`MyFilePath`). `LibraryReader` searches it after the archives (the fan-out is unchanged) and merges with `LibraryQuery.merge`: a passage needs half the query's terms in it or the file's title, scores 1 plus that share (above any archive's full-text score), and counts as named when the title has the query's key words. With no files, results are exactly as before. The search tool shows "Apartment lease, page 3 (My files)", `read` gives the page or passage with its neighbours, and the prompt gets one line about My files while there are any.
- **Reading and citing:** chips show the file's title and page, with "Your file, added Dec 3, 2026" as their source (never an old-edition note). The reader shows a PDF in PDFKit at the page (links open only http, https and mailto) and anything else as plain text in SwiftUI. No web view ever shows a user's file.

## Map place index

Search on the map (towns, streets, points of interest, and categories like "Pharmacies" sorted by distance) works offline from an index of each installed map pack. Everything is in `Almanac/Maps/`: `Gazetteer` (what the app talks to, `MapLibrary.places`), `PlaceIndexBuilder`, `PlaceIndex`, `PlaceSearch`, `PlaceCategory`, `PlaceDistance`. What each layer of the map data gives, and the category coverage, is in [MAINTAINING.md](MAINTAINING.md#place-search).

- **Building:** one pack at a time on a utility-priority task, the world map first, then smaller packs. Places come from z12, streets, water and islands from z14, points of interest from z15 where the pack has it (only under z14 tiles that have any); the world map gives places and water from the most detailed zoom with at most 8,000 tiles. Tiles are walked through the pack's directory, so only tiles it has are read, and repeated tiles (sea, forest) are skipped. Feature properties other than `name`, `name:en`, `kind`, `kind_detail` and `population` aren't decoded.
- **Resuming:** the scan writes to `cache/places/<pack id>.building.sqlite` and commits every 256 tiles with where it got to, so quitting, a crash or the Mac sleeping costs at most a batch. The last step merges street pieces by name (within about 1 km), names each row's nearest town ("Street · Toronto") and writes `<pack id>.sqlite` in one go (a temporary file renamed over the old one).
- **The index:** SQLite (GRDB): `place` rows numbered best first by rank, `place_fts` (FTS5, contentless, unicode61 without accents, prefix indexes for 1 to 3 letters) over the folded names and other names (`name` beside `name:en`: "Montréal" and "Montreal"), and an index on category and latitude. `meta` holds the schema version, pack id and the pack's size in bytes; an index whose `meta` doesn't match the installed pack is deleted and built again. Removing a pack (`MapLibrary.remove` → `Gazetteer.forget`) deletes its index, and at launch indexes of packs no longer installed are deleted. Bump `PlaceIndex.schemaVersion` whenever what a build writes changes.
- **Searching:** off the main thread. Every typed word must start a word of the name; the 300 most important matches and up to 200 within about 25 km of the map's centre are scored: whole name, then start of the name, then start of a word; plus the place's rank; minus a penalty that grows with the log of the distance. A category word ("pharmacy", "gas", "toilets") adds that category's nearest places. Repeats across packs (the world map's Toronto and the region's) are dropped. `Gazetteer.nearest(category:to:limit:maxKm:)` looks 2, 8 and 32 km around, then `maxKm`, and returns places nearest first; `Format.distance` writes "800 m", "1.2 km" or "0.5 mi" by locale.
- **Measuring:** `PlaceIndexTests` builds the fixtures in `fixtures/maps/` and a 500,000-row index and prints `MAP-INDEX-TIMING` lines (`grep MAP-INDEX-TIMING` in the test log); builds in the app log the same prefix with the pack, time and row count.

## Map search

The Map page's search floats at its top left (`MapSearchCard` in `Almanac/Maps/MapSearchViews.swift`, driven by `MapController`; the pure parts, tested in `MapSearchTests`, are in `MapSearchModel.swift`). There is no current location: "near" always means the map's centre, or a place the user picked.

- **Field:** ⌘F on the Map page puts the caret in it (`FindCommand.searchMap` → `MapController.focusSearch`). ↑ and ↓ walk the rows, Return picks one, Escape clears the field and then leaves it.
- **Empty and focused:** category shortcuts (`PlaceCategory.shortcuts`, at most eight in `shortcutOrder`) for the categories the installed packs have at least three places in (`Gazetteer.available`, worked out after each index opens; a z14 pack has no drinking water or toilets, so they don't show), and the last eight places and categories chosen (`RecentMapSearches`, UserDefaults `map.recents`, with **Clear**). UI tours and the unit-test host keep theirs in memory only.
- **Typing:** a search 90 ms after typing stops, off the main thread; the rows for the previous text stay until the new ones arrive. Rows are grouped by type, the best result's type first, then Library articles pinned on the map (`MapResultSection`), each with an icon, "Hospital · Toronto" and the straight-line distance from where the map's centre was. While packs are indexing the panel says "Getting places ready to search… 40%".
- **Categories:** a shortcut (or **Nearby** on a place card, around that place) lists the 20 nearest within 50 km, nearest first, and pins them on the map in their badge colours (`setResults` in `map.js`, the `results` layers in `style.js`); the map fits them beside the panel. The pointer over a row, or the arrow keys, grows its pin; clicking a pin chooses it.
- **Choosing:** the map glides to a place already near the view and flies (zooming out on the way) to one farther off, or jumps under Reduce Motion. The place card shows the name, what and where it is, coordinates (**Copy** writes `43.65860, -79.38820`), the distance from where it was searched, **Library article** when an article has its name, **Ask about this place** (a new chat with "Tell me about … in …" ready to send, and the article attached when there is one) and **Nearby** categories. A label clicked on the map is matched to the index for the same details (`MapPlaceMatch`).

### Places in answers

While map packs are installed the model has a `places` tool (`PlacesTool`): a place name or a kind ("pharmacy"), an optional `near` (a place name, looked up in the index; otherwise the map's centre, or the most detailed pack's centre before the map has been opened) and a `limit` (5, at most 10). It answers with one line per place, `[Name](almanac://map?lat=…&lon=…&name=…) · Pharmacy · Toronto · 350 m`, and tells the model that distances are straight-line and that it must not give directions or opening hours or say a place is open. The system prompt gains one line while the tool is there.

Answers may carry only web and mail links and these map links. `MapLink` parses them strictly: scheme `almanac`, host `map`, only `lat`, `lon` and `name`, each once, plain decimals in range (no exponents, `nan` or hex), the name one line of at most 80 characters; anything else of the app's (`almanac://settings`, `almanac-map:`, `zim:`), `file:` and `javascript:` stays plain text. A map link is rewritten in its exact shape before it's shown, is never handed to the system, and opens the Map page on that place (`MapLinkOpener`, set by `ConversationView`).

## Photos and files in chat

What the user adds in the chat, where it's kept, and what the model gets. The engine side (text and vision loads of the same model) is in [MAINTAINING.md › Photos](MAINTAINING.md#photos).

- **Photos** come from the photo button, ⌘V or a drop on the conversation or the text field, only while the loaded model reads images (`imageInput`; the catalog's `vision` flag). Anything ImageIO reads (PNG, JPEG, HEIC, TIFF, WebP, a GIF's first frame) up to 50 MB and 100 megapixels, at least 32 pixels on a side and under 200:1. `ImagePreparer` turns each into an sRGB JPEG with no metadata (no location, camera or dates), the way the camera held it, at most 1,280 vision tokens (1,024 on 16 GB Macs), never scaled up. Up to four per message, kept in `attachments/<thread id>/` (0700, files 0600), read back only through `AttachmentStore`'s path guard, and deleted with the thread.
- **Documents** dropped or pasted in the chat (`ComposerDrop.classify`) go to My files with `MyFiles.add(urls:)`: the same formats, caps, copies in `my-files/` (0700) and index as the Library page's **Add files…** (see [My files](#my-files)). The composer shows a quiet chip, "Added to My files: Lease.pdf", with reading progress while the file is read, and the question sent next carries one line naming those files so the model searches and reads them first (`ComposerFiles.hint`; kept by message id while Almanac runs, not saved). Kinds My files can't read get one calm line. The photo button stays photos only.
- **What the model gets:** the downscaled photos of the newest messages, up to four photos' worth of vision tokens across the thread (older ones become "[image shown earlier]"). Of My files it gets only text: search results and `read` passages, with the text Vision read from scanned PDF pages (OCR).
- **Scanned pages as pictures:** when `read` shows a passage of a scanned PDF page and the loaded model reads images, the page also goes to the model as a picture, so it reads stamps, handwriting and tables itself (`ScannedPages`). At most two per read, the page asked for first; each is drawn at 2,000 pixels, then put through `ImagePreparer` to the same token cap as a photo, and cached in `cache/my-files-pages/` (0700, files 0600; only plain files in that folder are read back, never a symlink). The pictures ride on the tool result: Qwen3.5's chat template renders a tool message's content like a user turn's, vision pads included, and mlx-swift-lm's Qwen3VL message generator gives every role its images. They count toward the same budget as photos, and that turn runs on the vision load (the next text-only question swaps back). They're never saved with the thread. Without a model that reads images, `read` gives the OCR text only; if the vision load fails, the answer is retried once without the pictures.
- Nothing here touches the network, runs anything from a file, or shows a user's document in a web view.

## Almanac drives

**Copy Almanac to a drive** (Settings › Library › Drives) puts Almanac and a Library on an external drive for a Mac without internet; **Install from a drive** (the same place, and onboarding) installs from one. The code is in `Almanac/Drive/`: `DriveManifest` (format and guards), `DriveVolumes` (formats, free space, finding drives), `DriveCopier` (`VerifiedCopy`, used both ways), `DriveDiskImage` (`hdiutil`), `DriveExport`, `DriveImport`, `DriveSessions` and `DriveViews` (the sheets), with the app wiring in `App/AppState+Drive.swift`. Nothing touches the network.

On the drive:

```text
Almanac Drive/
  Install Almanac.dmg       # fresh image of the running app: ditto --noqtn, then hdiutil create (UDZO, HFS+)
  READ ME.txt               # plain text: requirements, steps, the image's SHA-256
  Almanac Library/
    manifest.json           # written last; a drive without it is never offered
    .copy-state.json        # progress while copying; removed when done
    models/<model id>/<catalog file path>
    library/<file>.zim
    maps/<map id>.pmtiles
    maps/assets/<catalog asset path>   # the fonts and sprites the packs need
```

- **Which drives:** `statfs`'s `f_fstypename`. `apfs`, `hfs` and `exfat` are fine; `msdos` (FAT32: nothing of 4 GB or more) and anything else are refused in plain words, and so are the startup volume, the volume the data folder is on and read-only volumes. The app goes in a disk image so exFAT (no symlinks) doesn't break its frameworks.
- **What goes:** installed, complete items only (`DriveInventory`): models with `.ready` and every catalog file at its size, catalog Library files (any edition), map packs and the assets they need. Never My files, chats, memory, preferences or anything in `downloads/`. The Kiwix source and hash of each Library file come from `library/.sources.json` (`LibrarySourceStore`, written when a download or a drive install finishes).
- **Copying:** `VerifiedCopy` reads in 8 MB chunks, hashes while writing `<file>.partial`, flushes it and renames it only when its size and every expected hash match (the catalog's pin when there is one; on install also the manifest's). After a cancel or a pulled drive the next run proves a partial file by hashing it and the same bytes of the source, then carries on, or starts that file over. Making a drive saves `.copy-state.json` after every file; a second run skips files already there at the recorded size and hash, removes files of an earlier run that weren't chosen, and reuses the disk image if the same version made it. A failed `hdiutil` doesn't stop the copy: the manifest is written without `diskImage` and the sheet says the installer is missing. The Mac is kept awake (`.idleSystemSleepDisabled`) while either direction runs.
- **Installing:** files are staged in `downloads/from-drive/` and renamed into place; a model gets `.ready` once all its files are in, a Library file is opened like a finished download (smaller or earlier editions go), and maps refresh. The default selection is this Mac's recommended model if the drive has it (else the largest that fits), then everything else in the catalog's recommended order that fits in the recommended Library's room (half the free space, leaving 50 GB); nothing may be chosen past leaving 5 GB free. From onboarding, installing from a drive skips the recommended download step and queues nothing.
- **Finding drives:** `DriveWatcher` listens for `NSWorkspace` mount notifications while onboarding or Settings › Library is shown and looks at exactly two places on each `/Volumes/<name>`: `Almanac Drive/Almanac Library/manifest.json` and `Almanac Library/manifest.json`. **Have an Almanac drive?** and **Choose a Drive…** use the open panel instead, which needs no permission prompt.

### The manifest

```json
{
  "schema": 1, "appVersion": "0.3.0", "appBuild": "1", "minimumMacOS": "14.0", "architecture": "arm64",
  "created": "2026-12-03T10:00:00Z",
  "diskImage": {"path": "Install Almanac.dmg", "bytes": 21000000, "sha256": "…"},
  "files": [
    {"path": "library/wikimed_en_all_nopic_2026-10.zim", "bytes": 1234, "sha256": "…", "kind": "library", "itemID": "wikimed",
     "source": {"url": "https://download.kiwix.org/zim/other/wikimed_en_all_nopic_2026-10.zim", "sha256": "…", "bytes": 1234}}
  ]
}
```

Kinds: `model`, `library`, `map`, `map-asset` (item id `map-assets`). Every `sha256` is the hash of the file as copied to the drive.

**Schema versions.** `DriveManifest.currentSchema` is 1. Bump it for anything an older Almanac would misread: a new kind, a new required field, or a field whose meaning changes. An older app refuses a newer schema with "This drive was made by a newer version of Almanac." Unknown keys are ignored, so a new optional field an older app can safely skip doesn't need a bump.

**What the receiving Mac checks** (the drive is untrusted; each has a test in `DriveManifestTests`, `DriveImportTests` or `VerifiedCopyTests`):

- the manifest: at most 16 MB and 5,000 files, typed decoding with every field required, schema not newer, every kind known, sizes from 0 to 256 GB, no path listed twice ignoring case and Unicode normalization;
- each path: relative, no `..`, `.` or empty components, no backslash, NUL or other control characters, at most 1,024 bytes, and exactly where its kind and catalog item put it (`DriveLayout`): `models/<catalog model id>/<catalog file path>`, `library/<name>` with a safe `.zim` name (`KiwixURLPolicy.isAllowedFileName`) that starts with one of the item's edition prefixes, `maps/<catalog map id>.pmtiles`, `maps/assets/<catalog asset path>`. Unknown model, item or map ids are ignored. The destination is worked out from the kind and the catalog, never taken from the manifest;
- each file: no symbolic link anywhere from the Library folder down (`lstat`, and `O_NOFOLLOW` when it's opened), a regular file inside the Library folder after resolving, exactly the listed size, and copied only if it hashes to the manifest's SHA-256 and, for models, map packs and map assets, to the catalog's pin. A file that disagrees with the catalog is refused even if the manifest agrees. Library files have only the manifest's hash, so the check finds damage, not tampering; the sheet says so;
- the space: what's chosen must leave 5 GB free;
- files the manifest doesn't list (`._*`, `.DS_Store`, `.Spotlight-V100`, `.fseventsd`, `.Trashes`, `.copy-state.json`, anything else) are never read. Nothing from the drive is executed, loaded as code or handed to another app; the disk image is only named in the READ ME, never opened. Library files, maps and models are opened later by the same code as downloaded ones.

**Adding a kind:** add a case to `DriveManifest.Kind`, give it a drive path and a rule in `DriveLayout.target` that derives its destination from the catalog (with the catalog's hash if it pins one), list installed ones in `DriveInventory`, group them in `DriveImportPlanner.offer`, finish them in `DriveImporter.finish` and register them in `AppState.driveItemInstalled`. Bump `DriveManifest.currentSchema`, and add guard tests for the new layout.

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

- Almanac's data folder is on the internal disk only. The one exception is an Almanac drive: making one writes to a drive the user chooses, and installing reads from one (see [Almanac drives](#almanac-drives)).
- Contributor and agent rules live in [AGENTS.md](../AGENTS.md).
