#!/usr/bin/env python3
"""Validate catalog/catalog.json: structure, Kiwix and map sources, and every model file
(MLX entries must list the config, tokenizer and chat template, not just the weights),
each pinned by size and sha256 at the model's Hugging Face revision. Every model on offer must
read images ("vision": true, a vision_config in its config.json).

    Scripts/catalog_check.py [catalog.json] [--offline]

--offline checks structure only: no network."""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def fetch_json(url: str):
    req = urllib.request.Request(url, headers={"User-Agent": "AlmanacCatalogCheck/0.1"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.load(resp)


# Repo files an MLX install never reads.
MLX_IGNORED = {"README.md", ".gitattributes", "configuration.json"}
# Without these mlx-swift-lm can't load the model ("Error reading 'config.json'") or render a
# prompt ("This tokenizer does not have a chat template").
MLX_REQUIRED = ["config.json", "tokenizer.json", "tokenizer_config.json", "chat_template.jinja"]
SHA256 = re.compile(r"^[0-9a-f]{64}$")
# How a repo ships its image processor settings; a model that reads images pins one of them.
PROCESSOR_CONFIGS = ["preprocessor_config.json", "processor_config.json"]


def check_vision(model: dict) -> list[str]:
    """Offline: every model on offer reads images out of the box (its vision tower in the same
    weights, loaded by mlx-swift-lm's VLMModelFactory), so it says `"vision": true` and pins the
    processor config the vision loader reads. Retired models may be text-only."""
    ident = model.get("id")
    vision = model.get("vision")
    if vision is not None and not isinstance(vision, bool):
        return [f"{ident}: vision must be true or false"]
    errors = []
    if not model.get("retired") and vision is not True:
        errors.append(f'{ident}: every model on offer must read images ("vision": true); no separate vision model')
    paths = [f.get("path") for f in model.get("files") or []]
    if vision and model.get("engine") == "mlx" and not any(p in paths for p in PROCESSOR_CONFIGS):
        errors.append(f"{ident}: a model that reads images must list {' or '.join(PROCESSOR_CONFIGS)}")
    return errors


def check_model_files(model: dict) -> list[str]:
    """Offline: an MLX entry lists everything a load needs, each file pinned by size and sha256."""
    ident = model.get("id")
    files = model.get("files") or []
    paths = [f.get("path") for f in files]
    errors = [f"{ident}: duplicate file {p}" for p in {p for p in paths if paths.count(p) > 1}]
    for f in files:
        if not isinstance(f.get("bytes"), int) or f["bytes"] <= 0:
            errors.append(f"{ident}: {f.get('path')} needs bytes")
        if not SHA256.match(f.get("sha256") or ""):
            errors.append(f"{ident}: {f.get('path')} needs a sha256")
    if model.get("engine") == "mlx":
        errors += [f"{ident}: MLX model must list {p}" for p in MLX_REQUIRED if p not in paths]
        shards = [p for p in paths if p.endswith(".safetensors")]
        if not shards:
            errors.append(f"{ident}: MLX model lists no .safetensors weights")
        if len(shards) > 1 and "model.safetensors.index.json" not in paths:
            errors.append(f"{ident}: sharded MLX model must list model.safetensors.index.json")
    total = sum(f.get("bytes") or 0 for f in files)
    if model.get("bytes") != total:
        errors.append(f"{ident}: bytes {model.get('bytes')} != sum of files {total}")
    errors += check_vision(model)
    return errors


# Mac memory sizes (GB) that must each get exactly one recommended model.
TIERS = [16, 24, 32, 48, 64, 96, 128]
MAX_ALTERNATES = 2
# ModelFit.weightShare: a model's weights may fill at most this share of the Mac's memory.
WEIGHT_SHARE = 0.75


def model_fits(model: dict, memory_gb: int) -> bool:
    """ModelFit: the Mac has minMemoryGB, or its memory holds the weights in WEIGHT_SHARE."""
    physical = memory_gb << 30
    if model.get("minMemoryGB") is not None:
        return physical >= model["minMemoryGB"] << 30
    return physical >= math.ceil(max(0, model.get("bytes") or 0) / WEIGHT_SHARE)


def recommended_for(models: list[dict], memory_gb: int) -> list[dict]:
    """CatalogStore.recommendedModel: among models that aren't retired and fit, the ones
    recommended for the highest tier at or below this memory. More than one is ambiguous."""
    scored = []
    for m in models:
        if m.get("retired") or not model_fits(m, memory_gb):
            continue
        tiers = [t for t in m.get("recommendedFor") or [] if t <= memory_gb]
        if tiers:
            scored.append((max(tiers), m))
    if not scored:
        return []
    top = max(t for t, _ in scored)
    return [m for t, m in scored if t == top]


def check_tiers(models: list[dict]) -> list[str]:
    """Offline: one recommended model per memory tier, few alternates, retired models out of tiers."""
    errors: list[str] = []
    alternates = 0
    for m in models:
        ident = m.get("id")
        rec = m.get("recommendedFor") or []
        alt = m.get("alternativeFor") or []
        if not all(isinstance(t, int) and t > 0 for t in rec + alt):
            errors.append(f"{ident}: recommendedFor and alternativeFor are memory sizes in GB")
            continue
        if m.get("retired"):
            if rec or alt:
                errors.append(f"{ident}: a retired model can't be recommended or an alternate")
            continue
        if not m.get("blurb"):
            errors.append(f"{ident}: needs a blurb for onboarding")
        for t in rec:
            if not model_fits(m, t):
                errors.append(f"{ident}: recommended for {t} GB but doesn't fit it (weights over 75% of memory)")
        for t in alt:
            alternates += 1
            if t in rec:
                errors.append(f"{ident}: both recommended and an alternate for {t} GB")
            if not model_fits(m, t):
                errors.append(f"{ident}: alternate for {t} GB but doesn't fit it")
            if not any(t in (o.get("recommendedFor") or []) for o in models if o is not m and not o.get("retired")):
                errors.append(f"{ident}: alternate for {t} GB, but no other model is recommended for {t} GB")
    if alternates > MAX_ALTERNATES:
        errors.append(f"{alternates} alternates; keep it to {MAX_ALTERNATES} at most")
    for gb in TIERS:
        picks = recommended_for(models, gb)
        if len(picks) != 1:
            names = ", ".join(p["id"] for p in picks) or "none"
            errors.append(f"{gb} GB Macs need exactly one recommended model (got {names})")
        else:
            print(f"  {gb} GB: {picks[0]['id']}")
    return errors


def check_model(model: dict) -> list[str]:
    errors: list[str] = check_model_files(model)
    hf = model.get("hf") or {}
    repo = hf.get("repo")
    revision = hf.get("revision")
    if not repo or not revision:
        errors.append(f"{model.get('id')}: missing hf.repo or hf.revision")
        return errors

    try:
        meta = fetch_json(f"https://huggingface.co/api/models/{repo}/revision/{revision}")
    except Exception:
        try:
            meta = fetch_json(f"https://huggingface.co/api/models/{repo}")
        except Exception as e:
            errors.append(f"{model.get('id')}: cannot resolve HF repo {repo}: {e}")
            return errors

    remote_sha = meta.get("sha") or meta.get("id")
    if remote_sha and revision and not (
        remote_sha.startswith(revision) or revision.startswith(remote_sha[:12])
    ):
        # Soft warning: the pin is what matters, and repos keep moving after it.
        print(f"  note: {model['id']} pinned {revision[:12]}… remote tip {str(remote_sha)[:12]}…")

    try:
        tree = fetch_json(f"https://huggingface.co/api/models/{repo}/tree/{revision}?recursive=true")
    except Exception as e:
        errors.append(f"{model['id']}: cannot list {repo} at {revision[:12]}: {e}")
        return errors

    by_path = {f["path"]: f for f in tree if f.get("type") == "file"}
    listed = {entry["path"] for entry in model.get("files") or []}
    if model.get("engine") == "mlx":
        for path in sorted(set(by_path) - listed - MLX_IGNORED):
            errors.append(f"{model['id']}: repo file {path} is not in the catalog")
    if model.get("vision") and "config.json" in by_path:
        # The vision tower is in the same weights: its config sits beside the language model's.
        url = f"https://huggingface.co/{repo}/resolve/{revision}/config.json"
        try:
            if "vision_config" not in fetch_json(url):
                errors.append(f"{model['id']}: config.json has no vision_config, so it can't read images")
        except Exception as e:
            errors.append(f"{model['id']}: cannot read config.json: {e}")
    for entry in model.get("files") or []:
        path = entry["path"]
        remote = by_path.get(path)
        if not remote:
            errors.append(f"{model['id']}: missing remote file {path}")
            continue
        size = remote.get("size")
        if entry.get("bytes") != size:
            errors.append(f"{model['id']}: size mismatch {path}: catalog={entry.get('bytes')} remote={size}")
        lfs = remote.get("lfs") or {}
        if lfs.get("oid"):
            remote_sha = lfs["oid"]
        else:
            # Small files live in git, whose ids are sha1; hash the bytes the app will download.
            url = f"https://huggingface.co/{repo}/resolve/{revision}/{urllib.parse.quote(path)}"
            req = urllib.request.Request(url, headers={"User-Agent": "AlmanacCatalogCheck/0.1"})
            with urllib.request.urlopen(req, timeout=60) as resp:
                remote_sha = hashlib.sha256(resp.read()).hexdigest()
        if entry.get("sha256") != remote_sha:
            errors.append(f"{model['id']}: sha256 mismatch {path}: catalog={entry.get('sha256')} remote={remote_sha}")
    if not errors:
        print(f"  ok: {len(listed)} files pinned at {revision[:12]}")
    return errors


# Kiwix republishes monthly, so sizes drift; a small drift is a warning, a big one an error.
KIWIX_DRIFT_WARN = 0.0
KIWIX_DRIFT_FAIL = 0.25
WARNINGS: list[str] = []


def kiwix_variants(item: dict) -> list[tuple[str, str, int | None]]:
    """(kiwixName, flavour, bytes) for every edition an item can install, or every file of an
    item made of several (`members`)."""
    out = []
    for v in item.get("members") or []:
        if isinstance(v, dict) and v.get("kiwixName"):
            out.append((v["kiwixName"], v.get("flavour") or "", v.get("bytes")))
    if item.get("kiwixName"):
        out.append((item["kiwixName"], item.get("flavour") or "", item.get("bytes")))
    for v in (item.get("chooseOne") or {}).values():
        if isinstance(v, dict) and v.get("kiwixName"):
            out.append((v["kiwixName"], v.get("flavour") or "", v.get("bytes")))
    test = item.get("testVariant") or {}
    if test.get("kiwixName"):
        out.append((test["kiwixName"], test.get("flavour") or "", test.get("bytes")))
    return out


def file_prefix(name: str, flavour: str) -> str:
    """How the app recognises a Kiwix file on disk, whatever its edition (`CatalogZimVariant.filePrefix`)."""
    return f"{name}_{flavour}_" if flavour else f"{name}_"


def zim_list(item: dict, key: str) -> tuple[list[tuple[str, str, int | None]], list[str]]:
    """`members` or `earlier`: (kiwixName, flavour, bytes) for each entry, and what's wrong with them."""
    ident = item.get("id")
    value = item.get(key)
    if value is None:
        return [], []
    if not isinstance(value, list) or not value:
        return [], [f"{ident}: {key} must be a non-empty list"]
    out, errors = [], []
    for v in value:
        if not isinstance(v, dict) or not isinstance(v.get("kiwixName"), str) or not v["kiwixName"]:
            errors.append(f"{ident}: every one of {key} needs a kiwixName")
            continue
        if not isinstance(v.get("flavour"), str):
            errors.append(f"{ident}: {key} {v['kiwixName']} needs a flavour (\"\" for none)")
        out.append((v["kiwixName"], v.get("flavour") or "", v.get("bytes")))
    return out, errors


def overlapping(prefixes: list[str]) -> list[tuple[str, str]]:
    """Pairs of file prefixes where a file of one would also count as the other."""
    return [(a, b) for i, a in enumerate(prefixes) for b in prefixes[i + 1 :] if a.startswith(b) or b.startswith(a)]


def check_library_structure(item: dict) -> list[str]:
    """Offline: a Kiwix item names what to fetch and how big it is. An item made of several files
    (`members`) has no file of its own, and its `bytes` is theirs together; `earlier` editions of a
    single-file item can't be mistaken for the current one; `group` names a Settings section;
    `timeless` is a bool and a member's `name` (what citations call it) isn't blank."""
    ident = item.get("id")
    errors = [f"{ident}: missing {k}" for k in ("id", "name", "source") if not item.get(k)]
    members, member_errors = zim_list(item, "members")
    earlier, earlier_errors = zim_list(item, "earlier")
    errors += member_errors + earlier_errors
    variants = kiwix_variants(item)
    if not variants:
        errors.append(f"{ident}: kiwix item needs kiwixName, chooseOne or members")
    for name, _, size in variants:
        if not isinstance(size, int) or size <= 0:
            errors.append(f"{ident}: {name} needs bytes")
    if "members" in item:
        clash = [k for k in ("kiwixName", "flavour", "chooseOne", "testVariant", "earlier") if k in item]
        if clash:
            errors.append(f"{ident}: an item made of several files can't also have {', '.join(clash)}")
        if len(members) < 2:
            errors.append(f"{ident}: members needs at least two files (use kiwixName for one)")
        labels = [v.get("label") for v in item["members"] if isinstance(v, dict) and "label" in v]
        if any(not isinstance(label, str) or not label.strip() for label in labels):
            errors.append(f"{ident}: a member's label, when it has one, is the name the app shows for that file")
        elif len(set(labels)) != len(labels):
            errors.append(f"{ident}: two members have the same label")
        total = sum(size for _, _, size in members if isinstance(size, int))
        if item.get("bytes") != total:
            errors.append(f"{ident}: bytes is {item.get('bytes')}, its members add up to {total}")
    if "earlier" in item:
        if not item.get("kiwixName"):
            errors.append(f"{ident}: earlier editions need an item with a kiwixName")
        current = (item.get("kiwixName"), item.get("flavour") or "")
        if any((name, flavour) == current for name, flavour, _ in earlier):
            errors.append(f"{ident}: earlier lists the current edition")
    prefixes = [file_prefix(name, flavour) for name, flavour, _ in variants + earlier]
    if item.get("chooseOne") is None:
        for a, b in overlapping(prefixes):
            errors.append(f"{ident}: files named {a}… and {b}… can't be told apart")
    errors += check_description(item)
    if "timeless" in item and not isinstance(item["timeless"], bool):
        errors.append(f"{ident}: timeless must be true or false")
    group = item.get("group")
    if group is not None:
        if not isinstance(group, str) or not GROUP.match(group):
            errors.append(f"{ident}: group {group!r} must be a lowercase id like \"know-how\"")
        if item.get("chooseOne") is not None or item.get("required"):
            errors.append(f"{ident}: a Wikipedia or a required item can't be in a group")
    choose = item.get("chooseOne")
    if choose is not None:
        if not LANGUAGE.match(item.get("language") or ""):
            errors.append(f"{ident}: a Wikipedia needs a language code")
        if item.get("default") not in choose:
            errors.append(f"{ident}: default {item.get('default')!r} is not one of {sorted(choose)}")
        for key, v in choose.items():
            if not v.get("label"):
                errors.append(f"{ident}: chooseOne.{key} needs a label")
        errors += check_wikipedia_editions(ident, choose)
    return errors


# What onboarding and Settings show under a Library item's name: one plain line, a few words.
DESCRIPTION_MAX_CHARS = 80


def check_description(item: dict) -> list[str]:
    """Offline: every Library collection says what it's for in one short line, without a final period."""
    ident = item.get("id")
    text = item.get("description")
    if not isinstance(text, str) or not text.strip():
        return [f"{ident}: needs a description, one plain line on what it's for"]
    errors = []
    if text != text.strip() or "\n" in text:
        errors.append(f"{ident}: description must be one line without surrounding spaces")
    if text.endswith("."):
        errors.append(f"{ident}: description should not end with a period")
    if len(text) > DESCRIPTION_MAX_CHARS:
        errors.append(f"{ident}: description is {len(text)} characters; keep it under {DESCRIPTION_MAX_CHARS}")
    return errors


# A Wikipedia's editions, smallest first, and the Kiwix flavour of each: "mini" keeps the opening
# of every article, "nopic" every article without pictures, "maxi" everything.
WIKIPEDIA_EDITIONS = {"mini": "mini", "text": "nopic", "images": "maxi"}


def check_wikipedia_editions(ident: str, choose: dict) -> list[str]:
    """Offline: chooseOne keys are mini, text and images, each in its own flavour of the same
    Kiwix name, and each edition is bigger than the one before."""
    errors = []
    unknown = sorted(set(choose) - set(WIKIPEDIA_EDITIONS))
    if unknown:
        errors.append(f"{ident}: chooseOne keys {unknown} aren't editions ({list(WIKIPEDIA_EDITIONS)})")
    names = {v.get("kiwixName") for v in choose.values()}
    if len(names) > 1:
        errors.append(f"{ident}: every edition must be the same Kiwix name, not {sorted(map(str, names))}")
    for key, flavour in WIKIPEDIA_EDITIONS.items():
        if key in choose and choose[key].get("flavour") != flavour:
            errors.append(f"{ident}: chooseOne.{key} must be flavour {flavour!r}")
    sizes = [(key, choose[key].get("bytes")) for key in WIKIPEDIA_EDITIONS if key in choose]
    for (small, a), (big, b) in zip(sizes, sizes[1:]):
        if isinstance(a, int) and isinstance(b, int) and a >= b:
            errors.append(f"{ident}: chooseOne.{small} ({a} bytes) must be smaller than chooseOne.{big} ({b})")
    return errors


RECOMMENDED_TIERS = ["always", "small", "medium", "large"]


def check_rank(where: str, rank) -> list[str]:
    """A place in the recommended Library: {"tier": one of RECOMMENDED_TIERS, "order": int >= 0}."""
    if not isinstance(rank, dict):
        return [f"{where}: needs {{tier, order}}"]
    errors = []
    if rank.get("tier") not in RECOMMENDED_TIERS:
        errors.append(f"{where}: tier {rank.get('tier')!r} is not one of {RECOMMENDED_TIERS}")
    order = rank.get("order")
    if not isinstance(order, int) or isinstance(order, bool) or order < 0:
        errors.append(f"{where}: order must be a whole number >= 0")
    return errors


def check_recommended(data: dict) -> list[str]:
    """Offline: the recommended Library's ranking (see docs/MAINTAINING.md and RecommendedLibrary.swift)."""
    errors: list[str] = []
    places: dict[tuple, str] = {}

    def claim(rank: dict, name: str) -> None:
        key = (rank.get("tier"), rank.get("order"))
        if key in places and places[key] != name:
            errors.append(f"{name}: shares tier {key[0]} order {key[1]} with {places[key]}; give each its own order")
        places.setdefault(key, name)

    wiki_ranks = set()
    for item in data.get("library") or []:
        rec = item.get("recommended")
        if rec is None:
            continue
        ident = item.get("id")
        errors += check_rank(f"{ident}.recommended", rec)
        upgrade = rec.get("upgrade") if isinstance(rec, dict) else None
        if item.get("chooseOne") is not None:
            choose = item["chooseOne"]
            if "text" not in choose:
                errors.append(f"{ident}: a recommended Wikipedia needs a text edition")
            if upgrade is not None:
                errors += check_rank(f"{ident}.recommended.upgrade", upgrade)
                if "images" not in choose:
                    errors.append(f"{ident}: recommended.upgrade needs an images edition")
                elif isinstance(rec, dict) and rec.get("tier") in RECOMMENDED_TIERS and upgrade.get("tier") in RECOMMENDED_TIERS:
                    if RECOMMENDED_TIERS.index(upgrade["tier"]) < RECOMMENDED_TIERS.index(rec["tier"]):
                        errors.append(f"{ident}: recommended.upgrade can't rank above the text edition")
            wiki_ranks.add(json.dumps(rec, sort_keys=True))
            if isinstance(rec, dict):
                claim(rec, "Wikipedia")
                if isinstance(upgrade, dict):
                    claim(upgrade, "Wikipedia with images")
        else:
            if upgrade is not None:
                errors.append(f"{ident}: only a Wikipedia (chooseOne) has recommended.upgrade")
            size = item.get("bytes")
            if not isinstance(size, int) or isinstance(size, bool) or size <= 0:
                errors.append(f"{ident}: a recommended item needs bytes, which the recommendation adds up")
            if item.get("source") == "pmtiles" and not (item.get("map") or {}).get("overview"):
                errors.append(f"{ident}: region map packs rank through recommendedMaps, not recommended")
            if isinstance(rec, dict):
                claim(rec, ident)

    wikipedias = [i for i in data.get("library") or [] if i.get("chooseOne") is not None]
    if wiki_ranks and (len(wiki_ranks) > 1 or any(i.get("recommended") is None for i in wikipedias)):
        errors.append("every Wikipedia must have the same recommended rank (only the user's language is used)")

    maps = data.get("recommendedMaps")
    if maps is not None:
        for key in ("region", "nearby"):
            if maps.get(key) is not None:
                errors += check_rank(f"recommendedMaps.{key}", maps[key])
                if isinstance(maps[key], dict):
                    claim(maps[key], f"recommendedMaps.{key}")
        limit = maps.get("nearbyLimit")
        if limit is not None and (not isinstance(limit, int) or isinstance(limit, bool) or not 0 <= limit <= 20):
            errors.append("recommendedMaps.nearbyLimit must be a whole number from 0 to 20")
        unknown = set(maps) - {"region", "nearby", "nearbyLimit"}
        if unknown:
            errors.append(f"recommendedMaps: unknown keys {sorted(unknown)}")
    return errors


    """Flavour → size of the current file for a Kiwix name."""
def opds_flavours(name: str) -> dict[str, tuple[int, str]]:
    """Flavour → size and file name of the current file for a Kiwix name."""
    url = f"https://opds.library.kiwix.org/catalog/v2/entries?count=20&name={urllib.parse.quote(name)}"
    req = urllib.request.Request(url, headers={"User-Agent": "AlmanacCatalogCheck/0.1"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        body = resp.read().decode("utf-8", errors="replace")
    out: dict[str, int] = {}
    for entry in re.findall(r"<entry>(.*?)</entry>", body, re.S):
        if re.search(r"<name>(.*?)</name>", entry).group(1) != name:
            continue
        flavour = (re.search(r"<flavour>(.*?)</flavour>", entry) or [None, ""])[1] or ""
        link = re.search(r'<link\b[^>]*type="application/x-zim"[^>]*>', entry)
        size = re.search(r'length="(\d+)"', link.group(0)) if link else None
        href = re.search(r'href="([^"]+)"', link.group(0)) if link else None
        file = href.group(1).rsplit("/", 1)[-1].removesuffix(".meta4") if href else ""
        out[flavour] = (int(size.group(1)) if size else 0, file)
    return out


def size_drift(ident: str, label: str, current: int, size: int | None) -> list[str]:
    """A failure when Kiwix's file is far from the catalog's size; a warning when a little off."""
    drift = abs(current - (size or 0)) / max(current, 1)
    if drift > KIWIX_DRIFT_FAIL:
        return [f"{ident}: {label} is {current} bytes now, catalog says {size}"]
    if drift > KIWIX_DRIFT_WARN:
        WARNINGS.append(f"{ident}: {label} is {current} bytes now, catalog says {size} ({drift:.1%})")
    else:
        print(f"  ok: OPDS {label}")
    return []


def check_library(item: dict) -> list[str]:
    """Online: every name and flavour (every member's, for an item made of several) is in the
    Kiwix catalog, at about the catalog's size, in a file the app will recognise. Earlier editions
    only need to be recognisable, so Kiwix dropping one is fine."""
    errors: list[str] = []
    ident = item.get("id")
    current_total = 0
    for name, flavour, size in kiwix_variants(item):
        try:
            found = opds_flavours(name)
        except Exception as e:
            errors.append(f"{ident}: OPDS failed for {name}: {e}")
            continue
        if flavour not in found:
            errors.append(f"{ident}: OPDS has no {name} {flavour or '(no flavour)'} (has {sorted(found)})")
            continue
        current, file = found[flavour]
        current_total += current
        label = f"{name}_{flavour}" if flavour else name
        if not file.startswith(file_prefix(name, flavour)):
            errors.append(f"{ident}: Kiwix names the file {file}, which the app won't recognise as {label}")
        errors += size_drift(ident, label, current, size)
    if item.get("members") and not errors:
        errors += size_drift(ident, f"{ident} (all {len(item['members'])} files)", current_total, item.get("bytes"))
    return errors


MAX_LAT = 85.0511
ISO_COUNTRY = re.compile(r"^[A-Z]{2}$")
ISO_SUBDIVISION = re.compile(r"^[A-Z]{2}-[A-Z0-9]{1,3}$")
LANGUAGE = re.compile(r"^[a-z]{2,3}$")
GROUP = re.compile(r"^[a-z][a-z0-9-]*$")
BUILD = re.compile(r"^\d{8}$")
# GitHub release assets must be under 2 GiB.
MAX_MAP_BYTES = 1_950_000_000
MAP_FILL = "run Scripts/update-maps.sh"


def check_map_structure(item: dict, script_names: set[str]) -> list[str]:
    """Offline: a hosted map pack is pinned (size and sha256), small enough for a release asset,
    has the recipe it was cut to and says where it is."""
    ident = item.get("id")
    pack = item.get("map") or {}
    errors: list[str] = []
    if not (pack.get("url") or "").startswith("https://"):
        errors.append(f"{ident}: map pack needs an https map.url")
    if pack.get("extract"):
        errors.append(f"{ident}: map packs are hosted whole files now; move extract to map.recipe")
    size = item.get("bytes")
    if not isinstance(size, int) or size <= 0:
        errors.append(f"{ident}: map pack needs bytes ({MAP_FILL})")
    elif size > MAX_MAP_BYTES:
        errors.append(f"{ident}: {size} bytes is over the {MAX_MAP_BYTES} limit for release assets")
    if not SHA256.match(pack.get("sha256") or ""):
        errors.append(f"{ident}: map pack needs sha256 ({MAP_FILL})")
    if not BUILD.match(pack.get("sourceBuild") or ""):
        errors.append(f"{ident}: map pack needs sourceBuild YYYYMMDD ({MAP_FILL})")
    if not item.get("description"):
        errors.append(f"{ident}: map pack needs a description of its detail")
    recipe = pack.get("recipe")
    if not recipe:
        errors.append(f"{ident}: map pack needs map.recipe (bbox, maxzoom)")
    else:
        bbox = recipe.get("bbox") or []
        if len(bbox) != 4 or not all(isinstance(v, (int, float)) for v in bbox):
            errors.append(f"{ident}: bad recipe.bbox {bbox}")
        else:
            w, s, e, n = bbox
            if not (-180 <= w < e <= 180):
                errors.append(f"{ident}: recipe.bbox needs -180 <= west < east <= 180 (split packs at 180°): {bbox}")
            if not (-MAX_LAT <= s < n <= MAX_LAT):
                errors.append(f"{ident}: recipe.bbox needs -{MAX_LAT} <= south < north <= {MAX_LAT}: {bbox}")
        zoom = recipe.get("maxzoom")
        if not isinstance(zoom, int) or not 0 <= zoom <= 15:
            errors.append(f"{ident}: recipe.maxzoom must be 0–15")
    region = pack.get("region")
    if region is None:
        if not pack.get("overview"):
            errors.append(f"{ident}: map pack needs a region (continent, countries)")
    else:
        if not region.get("continent"):
            errors.append(f"{ident}: region needs a continent")
        countries = region.get("countries")
        if not isinstance(countries, list) or not all(ISO_COUNTRY.match(c or "") for c in countries):
            errors.append(f"{ident}: region.countries must be ISO 3166-1 alpha-2 codes: {countries}")
        if region.get("subdivision") and not ISO_SUBDIVISION.match(region["subdivision"]):
            errors.append(f"{ident}: bad region.subdivision {region['subdivision']}")
        if region.get("primary") and not countries:
            errors.append(f"{ident}: a continent can't be a country's main pack")
        for tz in region.get("timeZones") or []:
            if "/" not in tz:
                errors.append(f"{ident}: bad time zone {tz}")
    for script in pack.get("scripts") or []:
        if script not in script_names:
            errors.append(f"{ident}: no map fonts for script {script}")
    return errors


def check_maps_together(maps: list[dict]) -> list[str]:
    """Offline: each time zone suggests one pack, and each country with packs has one main pack at most."""
    errors: list[str] = []
    zones: dict[str, str] = {}
    primaries: dict[str, str] = {}
    urls: dict[str, str] = {}
    for item in maps:
        pack = item.get("map") or {}
        region = pack.get("region") or {}
        for tz in region.get("timeZones") or []:
            if tz in zones:
                errors.append(f"time zone {tz} suggests both {zones[tz]} and {item['id']}")
            zones[tz] = item["id"]
        if region.get("primary"):
            for c in region.get("countries") or []:
                if c in primaries:
                    errors.append(f"{c} has two main packs: {primaries[c]} and {item['id']}")
                primaries[c] = item["id"]
        if pack.get("url") in urls:
            errors.append(f"{item['id']} and {urls[pack['url']]} share {pack['url']}")
        urls[pack.get("url")] = item["id"]
    return errors


class _HeadRedirects(urllib.request.HTTPRedirectHandler):
    """urllib turns a redirected HEAD into a GET; GitHub assets redirect, and a GET would start a 2 GB body."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is not None:
            new.method = req.get_method()
        return new


def head_size(url: str) -> int:
    opener = urllib.request.build_opener(_HeadRedirects)
    req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "AlmanacCatalogCheck/0.1"})
    for attempt in range(3):
        try:
            with opener.open(req, timeout=60) as resp:
                return int(resp.headers.get("Content-Length") or -1)
        except urllib.error.HTTPError:
            raise
        except Exception:
            if attempt == 2:
                raise
            time.sleep(2)
    return -1


GITHUB_ASSET = re.compile(r"^https://github\.com/([^/]+)/([^/]+)/releases/download/([^/]+)/([^/]+)$")


def github_token() -> str | None:
    """GH_TOKEN or GITHUB_TOKEN, else the gh CLI's login, if any."""
    for name in ("GH_TOKEN", "GITHUB_TOKEN"):
        if os.environ.get(name):
            return os.environ[name]
    if shutil.which("gh"):
        proc = subprocess.run(["gh", "auth", "token"], capture_output=True, text=True)
        if proc.returncode == 0 and proc.stdout.strip():
            return proc.stdout.strip()
    return None


def github_api(path: str, token: str | None):
    headers = {"User-Agent": "AlmanacCatalogCheck/0.1", "Accept": "application/vnd.github+json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request("https://api.github.com" + path, headers=headers)
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.load(resp)


class GitHubRateLimited(Exception):
    """GitHub refused the request for rate limiting (CI shares unauthenticated limits per IP)."""


def is_rate_limited(e: Exception) -> bool:
    if not isinstance(e, urllib.error.HTTPError):
        return False
    if e.code == 429:
        return True
    remaining = e.headers.get("X-RateLimit-Remaining") if e.headers else None
    return e.code == 403 and (remaining == "0" or "rate limit" in str(e.reason).lower())


def check_github_assets(repo: str, items: list[tuple[dict, str, str]], token: str | None) -> list[str] | None:
    """Release assets by API, one request per tag: works for a private repo with a token, and
    is much faster than a HEAD per pack. `items` are (catalog item, tag, asset name)."""
    if not token:
        try:
            github_api(f"/repos/{repo}", None)
        except urllib.error.HTTPError as e:
            if is_rate_limited(e):
                raise GitHubRateLimited(str(e)) from e
            if e.code == 404:
                print(f"  note: hosted map packs not verified: {repo} is private and there's no GitHub token; set GH_TOKEN")
                return None
            raise
    errors: list[str] = []
    for tag in sorted({t for _, t, _ in items}):
        try:
            release = github_api(f"/repos/{repo}/releases/tags/{urllib.parse.quote(tag)}", token)
        except urllib.error.HTTPError as e:
            if is_rate_limited(e):
                raise GitHubRateLimited(str(e)) from e
            errors.append(f"release {tag} of {repo}: {e}")
            continue
        assets = {a["name"]: a for a in release.get("assets", [])}
        for item, t, name in items:
            if t != tag:
                continue
            asset = assets.get(name)
            if asset is None:
                errors.append(f"{item['id']}: {name} is not on release {tag}")
            elif asset.get("state") != "uploaded":
                errors.append(f"{item['id']}: {name} on release {tag} is {asset.get('state')}, not uploaded")
            elif asset.get("size") != item["bytes"]:
                errors.append(f"{item['id']}: {name} is {asset.get('size')} bytes, catalog says {item['bytes']}")
    return errors


def check_map_urls(maps: list[dict]) -> list[str]:
    """Online: every hosted pack is there, at the catalog's size. GitHub release assets are
    checked through the API (one request per release); other URLs with a HEAD."""
    pinned = [m for m in maps if isinstance(m.get("bytes"), int) and (m.get("map") or {}).get("url")]
    by_repo: dict[str, list[tuple[dict, str, str]]] = {}
    others: list[dict] = []
    for item in pinned:
        m = GITHUB_ASSET.match(item["map"]["url"])
        if m:
            by_repo.setdefault(f"{m.group(1)}/{m.group(2)}", []).append((item, m.group(3), m.group(4)))
        else:
            others.append(item)

    errors: list[str] = []
    token = github_token() if by_repo else None
    unverified = 0
    for repo, items in by_repo.items():
        try:
            found = check_github_assets(repo, items, token)
        except GitHubRateLimited as e:
            print(f"  warn: hosted map packs not verified: GitHub rate-limited the check ({e}); set GH_TOKEN")
            found = None
        except Exception as e:
            found = [f"GitHub {repo}: {e}"]
        if found is None:
            unverified += len(items)
        else:
            errors += found

    def check(item: dict) -> str | None:
        url = item["map"]["url"]
        try:
            size = head_size(url)
        except Exception as e:
            return f"{item['id']}: {url}: {e}"
        if size != item["bytes"]:
            return f"{item['id']}: {url} is {size} bytes, catalog says {item['bytes']}"
        return None

    with ThreadPoolExecutor(max_workers=16) as pool:
        errors += [e for e in pool.map(check, others) if e]
    if pinned and not errors and len(pinned) > unverified:
        print(f"  ok: {len(pinned) - unverified} map packs hosted at their catalog sizes")
    return errors


def check_map_assets_structure(assets: dict) -> list[str]:
    errors: list[str] = []
    paths = [f.get("path") for f in assets.get("files") or []]
    errors += [f"map asset listed twice: {p}" for p in {p for p in paths if paths.count(p) > 1}]
    for f in assets.get("files") or []:
        if not isinstance(f.get("bytes"), int) or not SHA256.match(f.get("sha256") or ""):
            errors.append(f"map asset {f.get('path')} needs bytes and sha256")
    return errors


def check_map_assets(assets: dict) -> list[str]:
    errors: list[str] = []
    for f in assets.get("files") or []:
        url = assets["base"] + urllib.parse.quote(f["path"])
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "AlmanacCatalogCheck/0.1"})
            with urllib.request.urlopen(req, timeout=60) as resp:
                data = resp.read()
            if f.get("bytes") and len(data) != int(f["bytes"]):
                errors.append(f"map asset size mismatch {f['path']}")
            if f.get("sha256") and hashlib.sha256(data).hexdigest() != f["sha256"]:
                errors.append(f"map asset sha256 mismatch {f['path']}")
        except Exception as e:
            errors.append(f"map asset {f['path']}: {e}")
    if not errors:
        print(f"  ok: {len(assets.get('files') or [])} map assets")
    return errors


def main() -> int:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    offline = "--offline" in sys.argv[1:]
    path = Path(args[0] if args else "catalog/catalog.json")
    data = json.loads(path.read_text())
    errors: list[str] = []

    if data.get("minMemoryGB", 0) < 16:
        errors.append("minMemoryGB must be >= 16")
    if not data.get("models"):
        errors.append("no models")
    if not data.get("library"):
        errors.append("no library items")
    ids = [i.get("id") for i in data.get("models", []) + data.get("library", [])]
    errors += [f"duplicate id {i}" for i in sorted({i for i in ids if ids.count(i) > 1})]

    assets = data.get("mapAssets") or {}
    script_names = {s for f in assets.get("files") or [] for s in f.get("scripts") or []}
    maps = [i for i in data["library"] if i.get("source") == "pmtiles"]
    languages = [i.get("language") for i in data["library"] if i.get("chooseOne")]
    errors += [f"two Wikipedias in {lang}" for lang in sorted({x for x in languages if languages.count(x) > 1})]
    # A file must count as one item only.
    owners = [
        (file_prefix(name, flavour), i.get("id"))
        for i in data["library"]
        if i.get("source") == "kiwix"
        for name, flavour, _ in kiwix_variants(i) + zim_list(i, "earlier")[0]
    ]
    for k, (a, owner_a) in enumerate(owners):
        for b, owner_b in owners[k + 1 :]:
            if owner_a != owner_b and (a.startswith(b) or b.startswith(a)):
                errors.append(f"files named {a}… ({owner_a}) and {b}… ({owner_b}) can't be told apart")

    print(f"Checking {path} (version {data.get('version')}){' offline' if offline else ''}")
    print("- memory tiers")
    errors.extend(check_tiers(data.get("models") or []))
    for m in data["models"]:
        print(f"- model {m.get('id')}")
        errors.extend(check_model_files(m) if offline else check_model(m))
    for lib in data["library"]:
        if lib.get("source") == "pmtiles":
            errors.extend(check_map_structure(lib, script_names))
        elif lib.get("source") == "kiwix":
            print(f"- library {lib.get('id')}")
            errors.extend(check_library_structure(lib))
            if not offline:
                errors.extend(check_library(lib))
    print("- recommended Library")
    errors.extend(check_recommended(data))
    print(f"- {len(maps)} map packs")
    errors.extend(check_maps_together(maps))
    if not offline:
        errors.extend(check_map_urls(maps))
    if assets:
        print("- map assets")
        errors.extend(check_map_assets_structure(assets))
        if not offline:
            errors.extend(check_map_assets(assets))

    if WARNINGS:
        print("\nWARN (Kiwix republished; update bytes when convenient):")
        for w in WARNINGS:
            print(" ", w)
    if errors:
        missing = [e for e in errors if MAP_FILL in e]
        print("\nFAIL:")
        for e in errors:
            if MAP_FILL not in e:
                print(" ", e)
        if missing:
            packs = sorted({e.split(":")[0] for e in missing})
            print(f"  {len(packs)} map packs aren't built and hosted yet ({MAP_FILL}), e.g. {packs[0]}")
        return 1
    print("\nOK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
