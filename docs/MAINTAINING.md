# Maintaining Almanac

The recurring manual work that keeps Almanac current: models, Library editions, maps, releases and licenses. Everything the app downloads is listed in [`catalog/catalog.json`](../catalog/catalog.json), which is edited by hand and validated by `make catalog-check`.

## Models

### Finding candidates

Look at [mlx-community on Hugging Face](https://huggingface.co/mlx-community). New releases from the big labs (Qwen, Gemma, Llama, Mistral and others) usually appear there within days as MLX conversions. Prefer the `-4bit` conversions of instruction-tuned models (`-it`, `-Instruct`, or chat models with no `-Base` suffix).

A model is worth evaluating when it:

- **Fits a memory tier.** The weights, the KV cache for a long answer and macOS itself must fit together. Rough download-size ceilings that work in practice:

  | Mac memory | Model download |
  |---|---|
  | 16 GB | up to about 7 GB (dense 8–12B) |
  | 24 GB | up to about 16 GB (for example 26B mixture-of-experts) |
  | 32 GB | up to about 21 GB (for example 35B-A3B) |
  | 48 GB | up to about 30 GB |
  | 64 GB and up | up to about 45 GB |

  Mixture-of-experts models (`A3B`, `A4B`) answer much faster than dense models of the same size, which matters more than a small quality gain.
- **Has a license that allows redistribution and use**, such as Apache-2.0 or MIT. Read the license on the base model's card, not only the conversion's. Avoid licenses with usage caps or acceptance gates, because Almanac downloads without a Hugging Face login.
- **Supports tool calling in its chat template.** Almanac searches the Library through tool calls. The repo must ship `chat_template.jinja` (or a template in `tokenizer_config.json`) that renders tools. Models without one can't search.
- **Loads in mlx-swift-lm.** The architecture must be supported by the `MLXLLM`/`MLXVLM` version Almanac pins in `project.yml`. Check the mlx-swift-lm release notes if the architecture is new.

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
   - `recommendedFor`: the memory tiers (in GB) where it should be the suggested model, and `alternativeFor` where it's offered as the other choice. `minMemoryGB` at the top of the catalog is the app's overall floor;
   - `hf.repo` and `hf.revision`;
   - `files`: every file a load reads, each with `bytes` and `sha256`. That's `config.json`, `tokenizer.json`, `tokenizer_config.json`, `chat_template.jinja`, the `.safetensors` shards with `model.safetensors.index.json` when sharded, and any `*processor_config.json` or `vocab.json` the repo ships. Hugging Face shows each file's SHA-256 on its page; the tree API (`/api/models/<repo>/tree/<revision>`) lists sizes and LFS hashes;
   - `bytes`: the sum of the files.
3. Run `make catalog-check`. It checks the structure offline, then confirms every file, size and hash against Hugging Face at the pinned revision.
4. Test a real install on a fresh data root, never your own: `ALMANAC_DATA_ROOT=/tmp/almanac-fresh build/Build/Products/Debug/Almanac.app/Contents/MacOS/Almanac`. Pick the model in onboarding, let it download, and ask a few questions.
5. Add the model to [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) (repo, base model, license) and to the README's model table. A unit test fails if a catalog model isn't credited.

## Library editions

Library collections come from Kiwix. The catalog names each one by its Kiwix `kiwixName` and `flavour` (for example `wikipedia_en_all` + `nopic`), not by a dated file. At download time the app asks the [Kiwix OPDS catalog](https://opds.library.kiwix.org/catalog/v2/entries?name=wikipedia_en_all) for the newest file and downloads that, so new editions need no catalog change.

When Kiwix publishes new editions:

- Update `bytes` for the item (or the variant under `chooseOne`/`testVariant`) to the new file's size, so the size shown before downloading stays honest. The OPDS entry lists it.
- Keep `id`, `kiwixName` and `flavour` stable. Installed files are recognized by their `<kiwixName>_<flavour>_` file-name prefix, so changing these makes the app forget what people already have.
- Check the two pinned test files still exist: the tiny fixture in the `Makefile` (`wikipedia_en_ray-charles_mini_…`) and the Top 100 fallback URL in `DownloadManager.resolveKiwixURL`. Kiwix removes old dated files after a while.
- Run `make catalog-check`, which confirms every Kiwix name still has an OPDS entry.

To add a new kind of collection, add an item with a new `id`, check its license on the Kiwix library and the source site, and add it to `THIRD_PARTY_NOTICES.md` (a unit test checks this too). The reader's credit line comes from the file's own metadata, so an unusual license may also need an entry in `ArticleAttribution.knownLicenses`.

## Maps

Map packs are regional extracts of Protomaps' daily OpenStreetMap builds, hosted as assets on a `maps-YYYY-MM` prerelease of this repository (never the latest release; GitHub limits assets to 2 GiB, so every pack stays under 1.95 GB). Each catalog entry keeps how it was cut in `map.recipe` (bbox, maxzoom) and the build in `map.sourceBuild`; the app downloads the whole file and checks its SHA-256. Rebuild a few times a year, or after changing or adding a recipe:

1. Install go-pmtiles and gh: `brew install pmtiles gh`, then `gh auth login` (on Linux, the go-pmtiles binary; `PMTILES=/path/to/pmtiles` points at another one).
2. `Scripts/update-maps.sh --build latest --dry-run` lists every pack's size; lower `maxzoom` or split the region for any it flags.
3. `Scripts/update-maps.sh --build YYYYMMDD --jobs 2` builds, uploads and writes `url`, `bytes`, `sha256` and `sourceBuild` into the catalog after each pack. It takes several hours (about 150 GB), retries stalled extracts and uploads, and skips finished packs when run again.
4. `make catalog-check` checks every asset is on the release at its catalog size, using `GH_TOKEN` or your gh login (without a token it can't see a private repository's releases, and says so).
5. Install a pack on a fresh data root and look at it in light and dark, then commit `catalog/catalog.json`. The script never commits or pushes.

Keep older `maps-*` releases while shipped versions of Almanac still point at them.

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
- [ ] Update Library `bytes`, and check the test fixture and Top 100 fallback URLs still resolve.
- [ ] Rebuild map packs if Protomaps has a meaningfully newer build.
- [ ] Bump Swift packages (`project.yml`) and CoreKiwix, then run `make test`, `make test-e2e` and a UI tour (`Scripts/ui-tour.sh`).
- [ ] Re-check licenses for anything that changed and update `THIRD_PARTY_NOTICES.md`.
- [ ] `make catalog-check` passes, and a fresh install works from onboarding to a cited answer.
- [ ] Cut a release.
