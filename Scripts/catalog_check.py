#!/usr/bin/env python3
"""Validate catalog/catalog.json: structure, HF URLs, sizes, LFS sha256 when present."""

from __future__ import annotations

import json
import sys
import urllib.error
import urllib.request
from pathlib import Path


def fetch_json(url: str):
    req = urllib.request.Request(url, headers={"User-Agent": "AlmanacCatalogCheck/0.1"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.load(resp)


def check_model(model: dict) -> list[str]:
    errors: list[str] = []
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
        # Soft warning — revisions move; sizes matter more for overnight
        print(f"  note: {model['id']} pinned {revision[:12]}… remote tip {str(remote_sha)[:12]}…")

    try:
        tree = fetch_json(f"https://huggingface.co/api/models/{repo}/tree/{revision}")
    except Exception:
        tree = fetch_json(f"https://huggingface.co/api/models/{repo}/tree/main")

    by_path = {f["path"]: f for f in tree if f.get("type") == "file"}
    total = 0
    for entry in model.get("files") or []:
        path = entry["path"]
        remote = by_path.get(path)
        if not remote:
            errors.append(f"{model['id']}: missing remote file {path}")
            continue
        size = remote.get("size") or (remote.get("lfs") or {}).get("size")
        if entry.get("bytes") and size and abs(int(entry["bytes"]) - int(size)) > 1024:
            errors.append(
                f"{model['id']}: size mismatch {path}: catalog={entry['bytes']} remote={size}"
            )
        total += int(size or 0)
        lfs = remote.get("lfs") or {}
        if entry.get("sha256") and len(entry["sha256"]) == 64 and lfs.get("oid"):
            if entry["sha256"] != lfs["oid"]:
                errors.append(f"{model['id']}: sha256 mismatch {path}")

    expected = model.get("bytes")
    if expected and total and abs(int(expected) - total) > 5_000_000:
        # Allow tokenizer/config drift
        print(f"  note: {model['id']} total remote {total} vs catalog {expected}")

    return errors


def check_library(item: dict) -> list[str]:
    errors: list[str] = []
    if item.get("source") != "kiwix":
        return errors
    name = item.get("kiwixName")
    choose = item.get("chooseOne")
    names = []
    if name:
        names.append(name)
    if choose:
        for v in choose.values():
            if isinstance(v, dict) and v.get("kiwixName"):
                names.append(v["kiwixName"])
    if item.get("testVariant", {}).get("kiwixName"):
        names.append(item["testVariant"]["kiwixName"])
    for n in names:
        try:
            url = f"https://opds.library.kiwix.org/catalog/v2/entries?count=5&name={n}"
            req = urllib.request.Request(url, headers={"User-Agent": "AlmanacCatalogCheck/0.1"})
            with urllib.request.urlopen(req, timeout=60) as resp:
                body = resp.read().decode("utf-8", errors="replace")
            if "<entry>" not in body:
                errors.append(f"{item.get('id')}: OPDS has no entry for {n}")
            else:
                print(f"  ok: OPDS {n}")
        except urllib.error.HTTPError as e:
            errors.append(f"{item.get('id')}: OPDS error for {n}: {e}")
        except Exception as e:
            errors.append(f"{item.get('id')}: OPDS failed for {n}: {e}")
    return errors


def main() -> int:
    path = Path(sys.argv[1] if len(sys.argv) > 1 else "catalog/catalog.json")
    data = json.loads(path.read_text())
    errors: list[str] = []

    if data.get("minMemoryGB", 0) < 16:
        errors.append("minMemoryGB must be >= 16")
    if not data.get("models"):
        errors.append("no models")
    if not data.get("library"):
        errors.append("no library items")

    print(f"Checking {path} (version {data.get('version')})")
    for m in data["models"]:
        print(f"- model {m.get('id')}")
        errors.extend(check_model(m))
    for lib in data["library"]:
        print(f"- library {lib.get('id')}")
        errors.extend(check_library(lib))

    if errors:
        print("\nFAIL:")
        for e in errors:
            print(" ", e)
        return 1
    print("\nOK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
