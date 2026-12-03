# Maintaining Almanac

The recurring manual work that keeps Almanac current: models, Library editions, maps, releases and licenses. Everything the app downloads is listed in [`catalog/catalog.json`](../catalog/catalog.json), which is edited by hand and validated by `make catalog-check`.

## Models

### Memory tiers

Almanac recommends one model for each size of Mac. Being opinionated keeps onboarding to one obvious choice.

| Mac memory | Recommended | Download | Why |
|---|---|---|---|
| 16, 18 and 24 GB | Qwen3.5 9B | 6.0 GB | Answered all 15 eval questions, faster than Gemma 4 12B (see the measurements below). 24 GB Macs get it too: nothing that fits 24 GB is both reliable at tool calls and quick (see Gemma 4 26B A4B below). |
| 32, 36, 48 and 64 GB | Qwen3.6 35B-A3B | 20.4 GB | Mixture of experts (3B active): the most capable model that fits 32 GB and stays quick. 64 GB Macs keep it rather than an 8-bit build (see below). |
| 96 GB and up | Qwen3.5 122B-A10B | 69.6 GB | The strongest permissively licensed model mlx-swift-lm can load: better instruction following and long-context reading than gpt-oss-120b (IFBench 76.1 vs 69.0, AA-LCR 66.9 vs 50.7) and much better across the Library's 34 languages. |

On 96 GB and up, Qwen3.6 35B-A3B is also offered under **Other models** as the faster choice (about three times the speed of the 122B).

Considered and rejected (late 2026), so they don't need checking again until something changes:

- **Gemma 4 12B (retired, still works where installed):** same Macs as Qwen3.5 9B, but on our eval 3 of 15 questions got no answer: two ran to the 2,048-token cap without writing an answer (one of them after a malformed tool call), and one searched four times in a loop and stopped. It was also slower.
- **Gemma 4 26B A4B (retired, still works where installed; was the 24 GB pick):** judged from published numbers, since the owner's Mac isn't used for model tests. It follows instructions well (IFEval 98.5 in the Gemma 4 report), but its tool calls are unreliable in exactly the way Gemma 4 12B failed in Almanac: BFCL v4 drops from 83.9% single-turn to 62.2% agentic (RedHatAI's evaluation of the base model), Qwen's comparison table has it far behind Qwen3.6 35B-A3B on tool benchmarks (MCPMark 14.2 vs 37.0, Tool Decathlon 12.0 vs 26.9), and MLX users report it switching to a malformed `call:name(...)` tool-call form under long, instruction-heavy prompts, which parsers drop and which leaves an empty answer (jundot/omlx#1846). Almanac's prompt plus Library passages is that kind of prompt. Other 24 GB candidates were worse fits: Qwen3.6 27B and Qwen3.8 27B are dense and too slow on 24 GB Macs, GLM-4.7-Flash is a thinking model with an untested tool path in Almanac, and Qwen3.6 35B-A3B needs 32 GB.
- **Qwen3.8 27B:** dense, so about 3–4 times slower to read the prompt and to write than the mixture-of-experts picks. With Library passages in the prompt, first words take far too long.
- **8-bit Qwen3.6 35B-A3B for 48 and 64 GB:** within a point or two of 4-bit in published tests, but twice the download (37.7 GB) and slower answers.
- **gpt-oss-120b:** weaker than Qwen3.5 122B-A10B at following instructions and reading long passages, and weak outside English.
- **Not loadable in mlx-swift-lm 3.33:** Qwen3.8-Flash-Next (`qwen4_exp`, and a custom Qwen license), Recursive Flint (`flint`), Mistral Small 4 (`mistral4` text), GLM-5.3-Flash (also 204 GB), and Inkling 2 Mini (vision loader only, and too new).
- **License:** Nemotron 3.5 (NVIDIA OpenMDW) and LFM2.5 (LFM Open License) aren't Apache-2.0 or MIT.

### Measured on an M1 Pro (32 GB)

The 15-question agent eval with a Library of Wikipedia Top 100, WikiMed mini, Wikivoyage and iFixit. Other builds were running at the same time, so the speeds are conservative. First words and total are medians; first words and cited answers count the 10 factual and multi-hop questions.

| Model | Load | First words | Total | Writing (tokens/s) | Reading (tokens/s) | Cited answers | No answer |
|---|---|---|---|---|---|---|---|
| Qwen3.5 9B | 2.2 s | 7.8 s | 10.5 s | 27 | 120 | 8/10 | 0/15 |
| Gemma 4 12B | 3.8 s | 8.9 s | 15.9 s | 14 | 77 | 7/10 | 3/15 |
| Qwen3.6 35B-A3B | 7.0 s | 4.9 s | 11.8 s | 20 | 246 | 10/10 | 0/15 |

Not measured: Gemma 4 26B A4B (judged from published numbers instead; see above) and Qwen3.5 122B-A10B (needs 96 GB). From now on, pick models from published benchmarks: don't download, load or benchmark models on the owner's Mac.

### Tiers, alternates and retired models

In `catalog/catalog.json`, each model says where it belongs:

- `recommendedFor`: memory sizes in GB where it's the recommended model. A Mac gets the model recommended for the highest tier at or below its memory that fits it, so 48 GB Macs get the 32 GB pick.
- `alternativeFor`: tiers where it's listed second under **Other models**, as the other choice. It must name a tier some other model is recommended for.
- `blurb`: the one line onboarding shows under its name. Alternates show "Faster answers, a little less capable." instead.
- `vision`: whether Almanac offers photos with it. Every model that isn't retired must say `true`. The retired Gemma 4 entries say `false`: their weights could read images, but Almanac keeps retired models text-only and never tried Gemma 4's vision path.
- `retired: true`: no longer offered. It's never recommended, and onboarding and Settings list it only on Macs that already have it, where it keeps working (use, repair, remove).

The rules, which `make catalog-check` enforces:

- Every model on offer reads images: `"vision": true` and a pinned processor config (offline), and a `vision_config` in its `config.json` (online). `Scripts/test_catalog_check.py` tests the rule and runs with `make test`.
- One recommended model per tier (16, 24, 32, 48, 64, 96 and 128 GB), and it must fit that tier.
- At most two alternates in the whole catalog.
- Retire a model instead of deleting it, so installs keep working. Installs live at `models/<id>@<revision>`, so keep its `id`, revision and files unchanged. A retired model has no `recommendedFor` or `alternativeFor`.

### Finding candidates

Look at [mlx-community on Hugging Face](https://huggingface.co/mlx-community). New releases from the big labs (Qwen, Gemma, Llama, Mistral and others) usually appear there within days as MLX conversions. Prefer the `-4bit` conversions of instruction-tuned models (`-it`, `-Instruct`, or chat models with no `-Base` suffix).

A model is worth evaluating when it:

- **Fits a memory tier.** The weights may fill at most three quarters of the Mac's memory (`ModelFit`), leaving room for macOS, the Library search and the model's working memory. See [Memory tiers](#memory-tiers) for the current pick in each.

  Mixture-of-experts models (`A3B`, `A4B`) answer much faster than dense models of the same size, which matters more than a small quality gain.
- **Has a license that allows redistribution and use**, such as Apache-2.0 or MIT. Read the license on the base model's card, not only the conversion's. Avoid licenses with usage caps or acceptance gates, because Almanac downloads without a Hugging Face login.
- **Supports tool calling in its chat template.** Almanac searches the Library through tool calls. The repo must ship `chat_template.jinja` (or a template in `tokenizer_config.json`) that renders tools. Models without one can't search.
- **Loads in mlx-swift-lm.** The architecture must be supported by the `MLXLLM`/`MLXVLM` version Almanac pins in `Package.resolved`. Check the mlx-swift-lm release notes if the architecture is new.
- **Reads images out of the box.** Every model in the catalog must have a vision tower in the same weights, loadable by mlx-swift-lm's `VLMModelFactory`; no separate vision model or projector download. To check: the repo's `config.json` has a `vision_config` (and an `image_token_id`), `model.safetensors.index.json` lists `vision_tower.*` (or `visual.*`) tensors, the repo ships `preprocessor_config.json` or `processor_config.json`, and its `model_type` is registered in `VLMModelFactory` (`Libraries/MLXVLM/VLMModelFactory.swift`) at the pinned version. See [Photos](#photos).

### Evaluating

Install the candidate on a test data root (see [Adding a model](#adding-a-model)), then run the fixed question set through the real app:

```bash
make build
EVAL_MODELS=/path/to/test-root/models Scripts/agent-eval.sh /tmp/eval-candidate
Scripts/agent_eval_summary.py /tmp/eval-candidate /tmp/eval-current   # compare with the current model
```

`Scripts/agent_eval_questions.json` holds 15 questions: factual, multi-hop, small talk, and questions the Library can't answer. Read `results.md` for each run. A good model:

- searches for factual and multi-hop questions, and doesn't search for small talk;
- answers from the sources it was given, with citation chips that point at the passage that supports each claim;
- says so when the Library doesn't have the answer, instead of inventing one;
- starts writing within a few seconds on the smallest Mac in its tier, and finishes typical answers in well under a minute.

Replace a catalog model only when the candidate is clearly better on these questions, not merely newer.

### Adding a model

1. Pin a revision: copy the commit hash from the repo's **Files and versions** tab.
2. Add an entry to `models` in `catalog/catalog.json`, using the existing entries as a template:
   - `id` (stable forever, since installs are stored as `models/<id>@<revision>`), `name`, `engine: "mlx"`;
   - `recommendedFor`, `alternativeFor` and `blurb` (see [Tiers, alternates and retired models](#tiers-alternates-and-retired-models)). Retire the model it replaces. `minMemoryGB` at the top of the catalog is the app's overall floor;
   - `hf.repo` and `hf.revision`;
   - `vision: true`: it reads images (see [Finding candidates](#finding-candidates)). `make catalog-check` fails for a model on offer without it;
   - `files`: every file a load reads, each with `bytes` and `sha256`. That's `config.json`, `tokenizer.json`, `tokenizer_config.json`, `chat_template.jinja`, the `.safetensors` shards with `model.safetensors.index.json` when sharded, and any `*processor_config.json` or `vocab.json` the repo ships (a model that reads images must list its `preprocessor_config.json` or `processor_config.json`). Hugging Face shows each file's SHA-256 on its page; the tree API (`/api/models/<repo>/tree/<revision>`) lists sizes and LFS hashes;
   - `bytes`: the sum of the files.
3. Run `make catalog-check`. It checks the structure offline, then confirms every file, size and hash against Hugging Face at the pinned revision.
4. Test a real install on a fresh data root, never your own: `ALMANAC_DATA_ROOT=/tmp/almanac-fresh build/Build/Products/Debug/Almanac.app/Contents/MacOS/Almanac`. Pick the model in onboarding, let it download, and ask a few questions.
5. Add the model to [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) (repo, base model, license) and to the README's model table. A unit test fails if a catalog model isn't credited.

### Photos

The catalog's Qwen models read photos with the vision tower that is already in their weights. `MLXEngine` loads each model one of two ways from the same folder, and only one is in memory at a time:

- **Text load** (`LLMModelFactory`, without the vision weights): every conversation without a photo. It keeps the prompt cache (`PromptCache`), so nothing changes for text-only chats.
- **Vision load** (`VLMModelFactory`, about 0.9 GB more): a conversation with a photo in it. The engine unloads the text load first, frees MLX's buffer cache, loads this one, and prefills the whole prompt on every pass (no cache reuse). It stays loaded while you keep chatting in that thread, and the next question in a text-only thread swaps back. `EngineLoadPlan` makes that choice and has unit tests.

Photos are downscaled on the way in (`ImagePreparer`): at most 1,280 vision tokens each (one token per 32×32 pixels for Qwen3.5), 1,024 on 16 GB Macs, and the same cap goes to mlx-swift-lm as `maxPixels`. A thread keeps its newest photos up to four photos' worth of tokens; older ones become "[image shown earlier]" (`ImageHistory`). Titles and other chores are text only and never load the vision model. If the vision load fails, the engine goes back to the text load, says "This model can't read images." and stops offering photos until the model is loaded again. Scanned pages of My files that `read` shows reach the model the same way, as pictures in the tool result; see [DEVELOPMENT.md › Photos and files in chat](DEVELOPMENT.md#photos-and-files-in-chat).

#### Photos and the prompt cache

Could the vision load reuse `PromptCache` snapshots for text-only turns, so one load would do for everything? Read in mlx-swift-lm 3.33.0:

- The vision model keeps M-RoPE position state outside the KV cache, in `LMOutput.State`: `qwen35.precomputedPositionIds` and `qwen35.ropeDeltas` (`Libraries/MLXVLM/Models/Qwen35.swift:19-22`, used at 1470-1518).
- Prefilling into a cache that already holds tokens needs that rope delta. `Qwen35.prepare` resolves it first (`Qwen35.swift:1797-1800`) through `QwenVL.continuationAnchor`, which throws `ContinuationStateError.missingState` when the cache offset is above 0 and the state has no `ropeDeltas` (`Libraries/MLXVLM/Models/QwenVL.swift:25-40`). The text-only decode path, `Qwen35.callAsFunction`, has a `precondition` on the same thing (`Qwen35.swift:1973-1978`): a crash, not an error, if it's ever reached with a warm cache and no delta.
- 3.33.0 has what reuse would need. `TokenIterator(input:model:cache:state:parameters:)` takes a state, and `TokenIterator.state` holds it after prefill and each decode step (`Libraries/MLXLMCommon/Evaluate.swift:1024-1029`, `1098-1110`, `1213-1217`). `prepareContinuation` anchors a warm prefill at the cache offset plus the carried delta, and runs the vision tower once over a new image in the remainder (`Qwen35.swift:1854-1971`). For a prefix without images, the delta is 0 (`Qwen3VL.swift:1472-1481`). Position state like this is what crashed reused caches in mlx-swift-lm issue #157; `ChatSession` was fixed in #399 and #419 by carrying the state between turns.
- Almanac's `PromptCache` keeps only `[KVCache]`. Every `TokenIterator` it builds passes no state, so a snapshot reused on the vision load would throw `missingState` at the first warm prefill. To reuse snapshots, each one would have to store the `LMOutput.State` that belongs with it. The answer snapshot (`keepAnswer`) would need it read back from the iterator after decoding, but `generateLoopTask` takes the iterator by value, so that would mean restructuring the generation loop.

So it's feasible but not free, and it's untested on a real model. This release ships the safe design above: text-only threads are exactly as before, and photo threads pay a full prefill. Before changing that, check on a real Mac that a vision-load snapshot, stored with its state, gives the same tokens as a cold prefill, for a text prefix and for a prefix that ends after a photo.

## Library editions

Library collections come from Kiwix. The catalog names each one by its Kiwix `kiwixName` and `flavour` (for example `wikipedia_en_all` + `nopic`), not by a dated file. At download time the app asks the [Kiwix OPDS catalog](https://opds.library.kiwix.org/catalog/v2/entries?name=wikipedia_en_all) for the newest file and downloads that, so new editions need no catalog change.

An item is one of three shapes:

- **One file:** `kiwixName` and `flavour` (`""` when Kiwix publishes the name without one, as for Stack Exchange and Project Gutenberg), with its `bytes`.
- **A choice:** a Wikipedia, with `chooseOne` editions of one `wikipedia_<lang>_all` name and, for English, a `testVariant`. The keys are fixed, smallest first: `mini` (flavour `mini`, "Summaries": the opening of every article and its infobox, about a quarter of text only), `text` (`nopic`, "Text only", the `default`) and `images` (`maxi`, "With images"). Onboarding's Customize lists them in that order. A Mac keeps one copy: once a bigger edition is downloaded and open, the smaller ones are deleted (Settings shows whichever is there as installed).

  Every catalog language has `mini` except Bengali and Swahili, for which Kiwix publishes none. To add one for a language: find the `mini` entry in `https://opds.library.kiwix.org/catalog/v2/entries?name=wikipedia_<lang>_all`, check the newest `wikipedia_<lang>_all_mini_YYYY-MM.zim` on [download.kiwix.org](https://download.kiwix.org/zim/wikipedia/) has a `.zim.meta4` with a SHA-256 (the app won't download a file without one), and add `"mini": {"kiwixName": "wikipedia_<lang>_all", "flavour": "mini", "bytes": <OPDS length>, "label": "Summaries"}`. `make catalog-check` checks the keys, flavours and that each edition is bigger than the one before, and online that each is on OPDS.
- **Several files:** `members`, a list of `kiwixName`, `flavour` and `bytes`, and no `kiwixName` of its own. Settings shows it as one row with one Get, one size and one Remove; the item's `bytes` is the members' sum. Get fetches the members one at a time, each as its own download (`<id>:<kiwixName>_<flavour>`, so pause, resume and a restart carry on with that file), and skips the ones already on the Mac. It counts as installed once every member is; with some of them it shows as partly downloaded, with Get to finish. Practical Q&A (12 Stack Exchange sites) and Appropriate technology (Appropedia, energypedia and WikiCiv, which is too small to offer on its own) are built this way. A member may have a `label`: the name the app shows for that file (in the Library browser, search results and the sources it cites) instead of the title inside the file. Give members one when their files share a title, as Project Gutenberg's subject collections do ("Project Gutenberg Library"): Technology and farming books labels them "Classic technology books" and "Classic farming books". Otherwise a catalog file is shown by its item's `name`, and a Wikipedia as "Wikipedia" (`LibraryTitles`).

Optional fields:

- `group`: the section of Settings › Library it's listed in, e.g. `"know-how"` (its title is in `CatalogLibraryItem.groupTitle`). Items without one are in the main list under Wikipedia.
- `onboarding: false`: not offered under "Add if you like" in onboarding. Keep that list short; the Know-how items are only in Settings.
- `earlier`: older editions of a one-file item that still count as installed, for when an item moves to another flavour. WikiMed moved from `mini` (174 MB, only each article's opening) to `nopic`: a Mac with the mini file keeps using it, Settings shows it as a smaller edition with **Get full version**, and the full version never downloads by itself (see [Updating editions](#updating-editions)). Once the current edition is downloaded and open, the earlier file is deleted, since it would only repeat search results.
- `timeless: true`: books and source texts that don't go out of date (Wikisource, the Project Gutenberg books). Citations show every source's name and edition ("Wikipedia · Oct 2026"), and, in the reader, a quiet "Edition from Mar 2024" when the edition is more than 18 months old (`CitationSource.oldAfterMonths`); timeless items never get that note.
- `label` on a member of an item made of several: what the app (and its citations) calls that file, e.g. "Classic technology books". Without one, a citation reads "<item name>: <the file's title>" ("Practical Q&A: Cooking"), or just the item's name when the file is no longer on the Mac.

When Kiwix publishes new editions:

- Update `bytes` for the item (or the variant under `chooseOne`/`testVariant`) to the new file's size, so the size shown before downloading stays honest. The OPDS entry lists it. For an item made of several files, update every member's `bytes` and set the item's `bytes` to their sum.
- Keep `id`, `kiwixName` and `flavour` stable. Installed files are recognized by their `<kiwixName>_<flavour>_` file-name prefix (`<kiwixName>_` without a flavour), so changing these makes the app forget what people already have. To move an item to another flavour, list the old one under `earlier`.
- Check the two pinned test files still exist: the tiny fixture in the `Makefile` (`wikipedia_en_ray-charles_mini_…`) and the Top 100 fallback URL in `DownloadManager.resolveKiwixURL`. Kiwix removes old dated files after a while.
- Run `make catalog-check`. It confirms every Kiwix name and member still has an OPDS entry in its flavour, at about the catalog's size, in a file named with the prefix the app looks for, and that a member list adds up to its item's `bytes`. Offline, it also checks that no two items (or an item and its earlier editions) have file names that could be mistaken for each other.

To add a collection:

1. Find it in the [Kiwix library](https://library.kiwix.org) and note its name and flavour (the OPDS entry: `https://opds.library.kiwix.org/catalog/v2/entries?name=<kiwixName>`). Prefer `nopic` for text-heavy collections; pictures rarely help an answer and can double the size.
2. Add an item with a new `id`, a short `name` and its one-line `description`, `group` and `onboarding` as above, and `bytes` from OPDS (for several files, `members` with each one's `bytes`, and their sum). Decide whether and where it ranks in the [recommended Library](#recommended-library).
   When you add an item, write its one-line description: what it's for, in plain words and about 6 to 12 words, without a final period ("Medical reference for emergencies and everyday health"). Onboarding shows it under the item's name in the recommended Library and in Customize, and Settings › Library before it's downloaded. Every Library collection needs one; `make catalog-check` fails without it.
3. Check its license on the source site's own license page, and add it to `THIRD_PARTY_NOTICES.md` (a unit test checks every Kiwix name, members included, is credited) and to the README's Library table.
4. Look at the file's metadata (`Title`, `Creator`, `License`): the reader's credit line is built from it. A collection whose file has no license, or a terse one, needs an entry in `ArticleAttribution.known`, keyed by its `Creator`.
5. Run `make catalog-check` and `make test`.

Project Gutenberg's subject collections (`gutenberg_en_lcc-*`) keep each book on one HTML page of up to 6 MB. The read tool picks passages from the whole page (`LibraryService.bookText`), so long books work, but very large collections are slow to download: Technology and farming books is 13 GB.

### Updating editions

Settings › Library has **Update Library automatically** (on by default). It covers Library files only: not models (pinned to a revision in the catalog, changed by a release) and not map packs (pinned to a `maps-*` release; a new pack reaches people when they Get it, so installed packs are left as they are).

**Where new editions come from.** The source of truth is Kiwix's OPDS catalog, not `catalog.json`: the catalog names each file by `kiwixName` and `flavour`, and once a day (at launch, then at most every 24 hours, `preferences.json` keeps `lastLibraryUpdateCheck`) the app asks OPDS for the newest file of each catalog Library file on the Mac, the same lookup Get uses. A file dated later than the one installed (`…_2026-10.zim` after `…_2026-04.zim`) is an update. So publishing a newer edition needs no catalog change and no release: Kiwix publishing it is enough. Releasing the app is only needed when the catalog itself changes (a new item, a flavour moving, sizes).

What is and isn't an update (`LibraryUpdatePlanner`):

- Same Kiwix name and flavour, later date only. Text only stays text only and Summaries stay Summaries; a Wikipedia never switches edition by itself.
- An `earlier` edition of an item (WikiMed's mini) gets newer minis like any other file. Moving it to the current flavour is **Get full version**, never automatic: when OPDS no longer lists the old flavour, the lookup's answer is another flavour, and that's not an update.
- Each file of an item made of several is updated on its own.
- Only files on the Mac count, so an item the user removed is never brought back. Files that aren't catalog editions (added with **Add a file…**, or named otherwise) are left alone, and so are items with a download of their own going, paused or failed.

With the setting on, an update starts by itself when the Mac is online on a network that isn't metered (no hotspot, cellular or Low Data Mode), no answer is being written, nothing else is downloading and onboarding and its downloads are done; the app looks every hour. It starts only if the new file leaves 50 GB free (the recommended Library's floor), counting the old file, which stays until the new one is in; otherwise it's skipped quietly and tried again later. An update the user cancels doesn't start by itself again. With the setting off nothing downloads by itself, but the daily check still runs, and the item's row shows "Update available" with **Update**, which uses the same download (it needs room for the file, not the 50 GB).

How an update runs: it downloads like any Library file (SHA-256 from Kiwix required, kiwix.org only, safe file name, resumable; in the sidebar and Settings it's a download of that item), staged as `downloads/<file>.zim.new` and recorded in `active.json` with the file it `replaces`. Once verified, `LibraryEditionFiles.replace` moves it into `library/` beside the old file, opens it (a file that doesn't open is deleted and the old one kept), then closes and deletes the old file, last. If the old file was removed meanwhile, the new one is dropped. After a crash, launch keeps the newest edition of each file that opens and deletes the others before the Library opens (search never sees two), and deletes staged `.zim.new` files no unfinished download lists.

## Recommended Library

Onboarding opens on one recommended Library picked for the free space on the Mac ("Almanac will download 38.2 GB · Customize"), so nobody has to think about what to install. Under that line it lists what's included, each item with its one-line `description`, and, once Almanac has measured this Mac's download speed, about how long it takes. `RecommendedLibrary` does the picking; the ranking is in the catalog.

### Ranking

A Library item ranks with `recommended`: a tier, then `order` within it (lower first, in steps of 10 so new items fit between). The tiers, roughly by value per GB (for a 16 GB Mac the floor is about 9.5 GB with the model):

| Tier | What | Catalog |
|---|---|---|
| `always` | The floor: the step-1 model (always first, not in the catalog), WikiMed, Appropriate technology, the world map (a 564 MB download), the suggested map region | `wikimed` 20, `appropriate-technology` 25, `map-world` 30, `recommendedMaps.region` 40 |
| `small` | Wikipedia in the Mac's language: text only if it fits together with everything else ranked before `large` (so it never crowds out the guides), else the summaries (`mini`) if they fit, else none; then Practical Q&A. A language without summaries has nothing to fall back to, so there text is picked whenever it fits where it stands | every Wikipedia: 10, `practical-qa` 20 |
| `medium` | Bigger guides and books, cheap and broadly useful first | `wikibooks` 10, `ifixit` 20, `wikivoyage` 30, `wikisource` 40, `classic-books` 50 (13 GB, so last) |
| `large` | A bigger Wikipedia edition (`recommended.upgrade`): the largest one whose extra bytes over the pick fit (summaries → text only → with images), replacing it rather than a second copy; then map packs near the region | every Wikipedia's upgrade: 10, `recommendedMaps.nearby` 20 |

```json
"recommended": {"tier": "medium", "order": 30}
"recommended": {"tier": "small", "order": 10, "upgrade": {"tier": "large", "order": 10}}
```

`recommendedMaps` at the top of the catalog places the suggested region (`ContentSuggestion.mapRegion`) and up to `nearbyLimit` packs around it: same continent, nearest first by the distance between the centres of their `map.recipe.bbox`, leaving out whole continents, packs inside the region and packs with `onboarding: false`.

**When you add an item, decide whether and where it ranks.** Most items don't need to; a ranked one should be worth its size to almost everyone. Every Wikipedia ranks the same, since only the Mac's language is used (English when the catalog has none of its languages). English-only items (WikiMed, the Know-how sources, iFixit, Wikivoyage and the like) are recommended in every language, in the same order: survival and how-to guides have no equivalent in most languages, and the model reads English and answers in the user's language. Only Wikipedia follows the language. A ranked item may have `onboarding: false` (the Know-how sources): onboarding's Customize still lists every ranked item, so a recommended one can be unchecked. Items made of several files count only their missing files, and an earlier edition counts as installed. `make catalog-check` checks the tiers, that no two ranks share a place, that every Wikipedia ranks the same, that ranked items have `bytes`, and that region map packs rank only through `recommendedMaps`.

### Budget

- Downloads may take half the free space and must leave 50 GB free: `min(free / 2, free − 50 GB)`, in decimal GB like the sizes the app shows (the two meet at 100 GB free). Free space is the data volume's "important usage" figure, which counts purgeable space.
- The `always` tier is recommended whole whenever it fits in `free − 50 GB`, even past the half. When it doesn't, nothing is picked and onboarding says how much space Almanac needs; **Customize** still lets people pick less.
- Everything else is added in rank order if it fits the running total; an item that doesn't fit is skipped and later, smaller ones still get in. Wikipedia's text only is the exception: it's picked only if the model, the `always` items, every `small` and `medium` item and text together fit in the allowance (already installed ones count as 0); otherwise the summaries are, and the `large` upgrade moves them up to text or images from what's left. When not even Wikipedia's smallest edition fits, onboarding says so, quoting that edition ("Wikipedia needs about 14 GB. Add it in Customize."). With the current catalog a 16 GB Mac in Toronto with English gets: 60 GB free, the floor plus one map (9.7 GB); 80 GB, the summaries, Practical Q&A and Wikivoyage (29.9 GB); 120 to 184 GB, the summaries and every other source (57.2 GB); from about 184.4 GB (twice the 39.4 GB of everything ranked before `large` plus 52.7 GB of text), text only with every other source (185 GB: 92.2 GB); 300 GB, text and everything else (95.5 GB); 1 TB, everything with Wikipedia's images (170 GB). A 32 GB Mac (20.4 GB model) switches to text at about 213 GB.
- Anything already on the Mac costs nothing and stays picked. An installed Wikipedia edition is kept, and upgraded like any pick when the bigger edition's whole download fits.
- **Continue** downloads the picks in this order, one at a time (see [DEVELOPMENT.md](DEVELOPMENT.md#how-downloads-work)); **Customize** opens the full pickers with exactly these checked.

`RecommendedLibraryTests.testPrintsTheTable` prints the picks for the real catalog at 60 GB, 120 GB, 130 GB, 300 GB and 1 TB (`grep RECOMMENDED-TABLE` in the test log); check it after changing ranks or sizes.

## Maps

Map packs are regional extracts of Protomaps' daily OpenStreetMap builds, hosted as assets on a `maps-YYYY-MM` prerelease of this repository (never the latest release; GitHub limits assets to 2 GiB, so every pack stays under 1.95 GB). Each catalog entry keeps how it was cut in `map.recipe` (bbox, maxzoom) and the build in `map.sourceBuild`; the app downloads the whole file and checks its SHA-256. Rebuild a few times a year, or after changing or adding a recipe:

1. Install go-pmtiles and gh: `brew install pmtiles gh`, then `gh auth login` (on Linux, the go-pmtiles binary; `PMTILES=/path/to/pmtiles` points at another one).
2. `Scripts/update-maps.sh --build latest --dry-run` lists every pack's size; lower `maxzoom` or split the region for any it flags.
3. `Scripts/update-maps.sh --build YYYYMMDD --jobs 2` builds, uploads and writes `url`, `bytes`, `sha256` and `sourceBuild` into the catalog after each pack. It takes several hours (about 150 GB), retries stalled extracts and uploads, and skips finished packs when run again.
4. `make catalog-check` checks every asset is on the release at its catalog size, using `GH_TOKEN` or your gh login (without a token it can't see a private repository's releases, and says so).
5. Install a pack on a fresh data root and look at it in light and dark, then commit `catalog/catalog.json`. The script never commits or pushes.

Keep older `maps-*` releases while shipped versions of Almanac still point at them.

### Place search

Search on the map reads each installed pack once, in the background, into a place index (`PlaceIndexBuilder`, see [DEVELOPMENT.md](DEVELOPMENT.md#map-place-index)). What it reads follows what Protomaps builds hold (surveyed on build 20261130; basemap schema 4):

| Layer | What becomes searchable | Complete at |
|---|---|---|
| `places` | countries, regions, towns, villages, hamlets, neighbourhoods (with `population`) | z12 |
| `earth` | island names | z14 |
| `water` | lake, bay and strait labels (points); rivers, streams and canals (lines, merged like streets) | z14 |
| `roads` | named streets, highways and trails (not rail, ferries or runways); one street is many pieces across tiles, merged by name within about 1 km | z14 |
| `pois` | named points of interest, plus unnamed ones in a category (drinking water, toilets…); street furniture (bus stops, entrances, benches) is left out | z15 (z14 has only a thin subset) |

Points of interest carry only `kind` (and `kind_detail`) as their category; there are no `amenity` or `shop` tags and no addresses with street names. The categories (`PlaceCategory.all`) and how well packs cover them:

| Category | Kinds | z15 packs (downtown Toronto) | z14 packs |
|---|---|---|---|
| Hospitals | hospital, emergency_room | 24 | most hospitals |
| Clinics | clinic, doctors | 283 | almost none |
| Pharmacies | pharmacy, chemist | 304 | about 3% |
| Fuel | fuel | 53 | about 1 in 10 |
| Drinking water | drinking_water, water_point | 320 | none |
| Toilets | toilets | 239 | none |
| Shelters | shelter, homeless_shelter, wilderness_hut, alpine_hut | 45 | a few |
| Groceries | supermarket, grocery, greengrocer, convenience, general, marketplace | 816 | supermarkets |
| Restaurants | restaurant, fast_food, cafe, food_court | 4,461 | about 1% |
| Police and fire | police, fire_station, ems_station, ambulance_station | 45 | most |
| Places to stay | hotel, motel, hostel, guest_house, camp_site, caravan_site, chalet | 92 | about 40% |

When a new Protomaps basemap version renames layers, kinds or properties, check these against a small extract (`pmtiles extract … --bbox=… --maxzoom=15`), update `PlaceCategory`, `PlaceKinds` and `PlaceIndexBuilder`, and **bump `PlaceIndex.schemaVersion`** so every index is built again. Bump it too for any change to what a build writes (tables, ranks, zooms, merging). The test fixtures in `fixtures/maps/` say how they were cut.

### Directions

Almanac has no offline routing. What it would take, and why it isn't built, is in [ROUTING.md](ROUTING.md).

## Swift packages

`project.yml` says which packages Almanac uses and the lowest version of each (`from:`).
`Package.resolved` at the repository root pins the exact version and commit of every package,
including the ones they pull in, and every build uses exactly those: `make gen` copies it into the
generated project and `make build`, `make test` and `Scripts/release.sh` pass
`-onlyUsePackageVersionsFromResolvedFile`, so nothing moves to a newer version on its own. A build
fails instead of resolving if `project.yml` and `Package.resolved` disagree (say, after adding a
package).

To update, quarterly or when a package has a fix you want:

1. `make update-packages`. It resolves from scratch to the newest versions `project.yml` allows,
   writes the result to `Package.resolved` and prints `git diff --stat Package.resolved`. After
   adding, removing or changing a package in `project.yml`, run it too.
2. Read the diff: every version that moved, and whether any package or dependency is new. Skim the
   release notes of anything that moved, and be wary of a new transitive dependency.
3. `make test`, `make test-e2e` and a UI tour (`Scripts/ui-tour.sh`).
4. Update [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) for any version or license that
   changed, then commit `Package.resolved` (with `project.yml` if it changed) in one commit.

Never edit `Package.resolved` by hand.

## Releases

See [RELEASING.md](RELEASING.md) for cutting a release, ad-hoc signing and Sparkle updates.

## Licenses

[`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) is the single list of everything Almanac is built on or downloads. The app bundles it and shows it in **Help › Acknowledgements**, and a test keeps the bundled copy identical to the repository's. Update it when you:

- add or update a Swift package (check its `LICENSE`, and the licenses of anything it vendors);
- move to a new CoreKiwix release (`Scripts/fetch-corekiwix.sh`). Update the version, the libkiwix and libzim source links, and the bundled libraries, which you can read from the version headers in the xcframework's `Headers/`;
- change MapLibre GL JS or Protomaps Basemaps in `Almanac/Maps/Web/` (their license files sit next to them);
- add a model, a Library collection or a map source.

Each entry names the component, version, license and copyright holder, read from the upstream license file. Permissive licenses share one full text at the end of the file; anything with extra terms (ICU, Sparkle, MapLibre) gets its own. Keep the GPL source pointers for CoreKiwix accurate, since the GPL requires them.

## Every quarter

- [ ] Look for better models in each memory tier, and evaluate any promising ones.
- [ ] Update Library `bytes` (every member's, for items made of several files), and check the test fixture and Top 100 fallback URLs still resolve.
- [ ] Rebuild map packs if Protomaps has a meaningfully newer build.
- [ ] Bump Swift packages (`make update-packages`, see [Swift packages](#swift-packages)) and CoreKiwix, then run `make test`, `make test-e2e` and a UI tour (`Scripts/ui-tour.sh`).
- [ ] Re-check licenses for anything that changed and update `THIRD_PARTY_NOTICES.md`.
- [ ] `make catalog-check` passes, and a fresh install works from onboarding to a cited answer.
- [ ] Cut a release.
