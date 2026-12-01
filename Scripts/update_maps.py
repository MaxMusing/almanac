#!/usr/bin/env python3
"""Builds the catalog's map packs with go-pmtiles and hosts them on a GitHub release.
Run through Scripts/update-maps.sh, which explains when and how."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "catalog" / "catalog.json"
REPO = "MaxMusing/almanac"
BUILDS = "https://build-metadata.protomaps.dev/builds.json"
SOURCE = "https://build.protomaps.com/{build}.pmtiles"
ASSET_URL = "https://github.com/" + REPO + "/releases/download/{tag}/{id}.pmtiles"
# GitHub refuses release assets of 2 GiB or more; keep a margin.
MAX_BYTES = 1_950_000_000
NOTES = (
    "Offline map packs for Almanac, cut from the Protomaps daily build {build}. Almanac downloads "
    "them from here; this is not an app release.\n\n"
    "Map data © OpenStreetMap contributors, available under the Open Database License (ODbL). "
    "Basemap by Protomaps (https://protomaps.com)."
)

PMTILES = os.environ.get("PMTILES", "pmtiles")
lock = threading.Lock()


def log(line: str) -> None:
    with lock:
        print(line, flush=True)


def run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw)


STALL_SECONDS = 120
ATTEMPTS = 3


class Stalled(Exception):
    pass


def allocated(path: Path | None) -> int:
    """Bytes actually on disk. go-pmtiles preallocates its (sparse) output at full size, so the
    file's length doesn't move while tiles arrive; its allocated blocks do."""
    if path is None or not path.exists():
        return 0
    return path.stat().st_blocks * 512


def watched(cmd: list[str], grows: Path | None, timeout: float, log_path: Path) -> None:
    """Runs `cmd`, killing it when `grows` stops filling in for STALL_SECONDS, or after `timeout`.
    go-pmtiles can hang on a request and never return. Until the output has data, a growing log
    counts as progress (it's fetching directories); after that only the output's blocks do,
    since a progress bar can redraw without progress."""
    with log_path.open("w") as out:
        proc = subprocess.Popen(cmd, stdout=out, stderr=subprocess.STDOUT, text=True)
        started = last_change = time.time()
        last_blocks, last_log = 0, 0
        while proc.poll() is None:
            time.sleep(5)
            now = time.time()
            blocks, log_size = allocated(grows), log_path.stat().st_size
            if blocks > last_blocks or (blocks == 0 and log_size != last_log):
                last_change = now
            last_blocks, last_log = max(blocks, last_blocks), log_size
            reason = None
            if grows is not None and now - last_change > STALL_SECONDS:
                reason = f"no progress for {STALL_SECONDS} s"
            elif now - started > timeout:
                reason = f"still running after {int(timeout)} s"
            if reason:
                proc.kill()
                proc.wait()
                raise Stalled(reason)
    if proc.returncode != 0:
        tail = log_path.read_text(errors="replace").strip()[-400:]
        raise subprocess.CalledProcessError(proc.returncode, cmd, stderr=tail)


def retrying(ident: str, what: str, attempt_once) -> None:
    for attempt in range(1, ATTEMPTS + 1):
        try:
            attempt_once()
            return
        except (Stalled, subprocess.CalledProcessError) as e:
            why = str(e) if isinstance(e, Stalled) else f"exit {e.returncode}: {e.stderr}"
            if attempt == ATTEMPTS:
                raise RuntimeError(f"{what} failed {ATTEMPTS} times; last: {why}") from e
            log(f"  {ident}: {what} {why}; retrying ({attempt + 1}/{ATTEMPTS})")


def latest_build() -> str:
    req = urllib.request.Request(BUILDS, headers={"User-Agent": "AlmanacMaps/0.1"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        builds = json.load(resp)
    keys = sorted(b["key"] for b in builds if re.fullmatch(r"\d{8}\.pmtiles", b.get("key", "")))
    if not keys:
        raise SystemExit(f"No builds listed at {BUILDS}")
    return keys[-1].split(".")[0]


def load() -> dict:
    return json.loads(CATALOG.read_text())


def save(data: dict) -> None:
    """In place, in the file's own style (2-space JSON, UTF-8, trailing newline)."""
    tmp = CATALOG.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    tmp.replace(CATALOG)


def release_assets(tag: str) -> dict[str, int] | None:
    """Asset sizes by name, or None when the release doesn't exist."""
    proc = subprocess.run(
        ["gh", "release", "view", tag, "--repo", REPO, "--json", "assets"], capture_output=True, text=True)
    if proc.returncode != 0:
        if "not found" in proc.stderr.lower():
            return None
        raise SystemExit(f"gh release view {tag} failed: {proc.stderr.strip()}")
    return {a["name"]: int(a["size"]) for a in json.loads(proc.stdout).get("assets", [])}


def ensure_release(tag: str, build: str) -> dict[str, int]:
    assets = release_assets(tag)
    if assets is None:
        log(f"Creating prerelease {tag} on {REPO}")
        run([
            "gh", "release", "create", tag, "--repo", REPO, "--prerelease", "--latest=false",
            "--title", f"Map packs (Protomaps build {build})", "--notes", NOTES.format(build=build),
        ])
        assets = {}
    return assets


def recipe(item: dict) -> tuple[list[float], int]:
    r = (item.get("map") or {}).get("recipe") or {}
    return r.get("bbox") or [], r.get("maxzoom", -1)


def extract_args(item: dict, source: str, out: Path, threads: int, dry: bool = False) -> list[str]:
    bbox, maxzoom = recipe(item)
    args = [
        PMTILES, "extract", source, str(out), "--bbox=" + ",".join(repr(float(v)) for v in bbox),
        f"--maxzoom={maxzoom}", f"--download-threads={threads}",
    ]
    if dry:
        args.append("--dry-run")
    return args


def planned_size(item: dict, source: str, threads: int) -> int | None:
    """go-pmtiles' own estimate, from its directories only ("archive size of 109 MB")."""
    with tempfile.TemporaryDirectory() as tmp:
        proc = subprocess.run(
            extract_args(item, source, Path(tmp) / "x.pmtiles", threads, dry=True), capture_output=True, text=True)
    m = re.search(r"archive size of ([\d.]+) (B|kB|KB|MB|GB)", proc.stdout + proc.stderr)
    if not m:
        return None
    scale = {"B": 1, "kB": 1e3, "KB": 1e3, "MB": 1e6, "GB": 1e9}[m.group(2)]
    return int(float(m.group(1)) * scale)


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def is_done(item: dict, build: str, tag: str, assets: dict[str, int]) -> bool:
    pack = item["map"]
    name = f"{item['id']}.pmtiles"
    return (
        bool(pack.get("sha256")) and bool(item.get("bytes")) and pack.get("sourceBuild") == build
        and pack.get("url") == ASSET_URL.format(tag=tag, id=item["id"]) and assets.get(name) == item["bytes"]
    )


def build_pack(item: dict, args, source: str, workdir: Path, data: dict) -> tuple[str, int]:
    ident = item["id"]
    started = time.time()
    tmp = Path(tempfile.mkdtemp(prefix=ident + "-", dir=workdir))
    out = tmp / f"{ident}.pmtiles"
    try:
        log(f"  {ident}: extracting z0–{recipe(item)[1]}…")
        # At worst ~1 MB/s, so a 1.9 GB pack gets about 40 min before it counts as hung.
        expected = item.get("bytes") or MAX_BYTES

        def extract() -> None:
            out.unlink(missing_ok=True)
            watched(extract_args(item, source, out, args.threads), out, 600 + expected / 1e6, tmp / "extract.log")

        retrying(ident, "extract", extract)
        size = out.stat().st_size
        if size >= MAX_BYTES:
            raise RuntimeError(
                f"{size / 1e9:.2f} GB is over the {MAX_BYTES / 1e9:.2f} GB limit for release assets: "
                "lower map.recipe.maxzoom or split the region in catalog/catalog.json")
        digest = sha256(out)
        if args.no_upload:
            keep = ROOT / "build" / "maps"
            keep.mkdir(parents=True, exist_ok=True)
            shutil.move(str(out), keep / out.name)
            log(f"  {ident}: {size / 1e9:.3f} GB sha256 {digest} → build/maps/{out.name} (not uploaded)")
            return ident, size
        log(f"  {ident}: {size / 1e9:.3f} GB, uploading…")
        upload = ["gh", "release", "upload", args.tag, str(out), "--repo", REPO, "--clobber"]
        retrying(ident, "upload", lambda: watched(upload, None, 600 + size / 1e6, tmp / "upload.log"))
        with lock:
            pack = item["map"]
            pack["url"] = ASSET_URL.format(tag=args.tag, id=ident)
            pack["sha256"] = digest
            pack["sourceBuild"] = args.build
            item["bytes"] = size
            save(data)
        log(f"  {ident}: done in {int(time.time() - started)} s")
        return ident, size
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main() -> int:
    p = argparse.ArgumentParser(description="Build and host Almanac's map packs (see Scripts/update-maps.sh).")
    p.add_argument("--build", default="latest", help="Protomaps build, e.g. 20261130, or latest")
    p.add_argument("--tag", help="release tag (default maps-YYYY-MM of the build)")
    p.add_argument("--only", default="", help="comma-separated catalog ids")
    p.add_argument("--jobs", type=int, default=2, help="packs built at once (each needs up to 2 GB of disk)")
    p.add_argument("--threads", type=int, default=4, help="download threads per pack")
    p.add_argument("--dry-run", action="store_true", help="list what would be built and its size; change nothing")
    p.add_argument("--no-upload", action="store_true", help="build into build/maps/ only; leave the release and catalog")
    args = p.parse_args()

    if args.build == "latest":
        args.build = latest_build()
    if not re.fullmatch(r"\d{8}", args.build):
        raise SystemExit(f"--build must be YYYYMMDD or latest, not {args.build}")
    args.tag = args.tag or f"maps-{args.build[:4]}-{args.build[4:6]}"
    source = SOURCE.format(build=args.build)
    try:
        req = urllib.request.Request(source, method="HEAD", headers={"User-Agent": "AlmanacMaps/0.1"})
        urllib.request.urlopen(req, timeout=60).close()
    except Exception as e:
        raise SystemExit(f"Can't reach {source}: {e}")

    data = load()
    only = {i for i in args.only.split(",") if i}
    items = [i for i in data["library"] if i.get("source") == "pmtiles" and (not only or i["id"] in only)]
    missing = only - {i["id"] for i in items}
    if missing:
        raise SystemExit(f"Not map packs in the catalog: {', '.join(sorted(missing))}")
    bad = [i["id"] for i in items if len(recipe(i)[0]) != 4 or not 0 <= recipe(i)[1] <= 15]
    if bad:
        raise SystemExit(f"Map packs without a valid map.recipe: {', '.join(bad)}")

    uploading = not (args.dry_run or args.no_upload)
    if uploading:
        assets = ensure_release(args.tag, args.build)
    else:
        try:
            assets = (release_assets(args.tag) or {}) if shutil.which("gh") else {}
        except SystemExit as e:
            print(f"(Can't read the release, so nothing counts as up to date: {e})")
            assets = {}
    todo = [i for i in items if not is_done(i, args.build, args.tag, assets)]
    print(f"Protomaps build {args.build} → release {args.tag}: {len(todo)} to build, {len(items) - len(todo)} up to date")

    if args.dry_run:
        over = []
        with ThreadPoolExecutor(max_workers=max(1, args.jobs * 2)) as pool:
            sizes = dict(zip([i["id"] for i in todo], pool.map(lambda i: planned_size(i, source, args.threads), todo)))
        for item in todo:
            size = sizes[item["id"]]
            flag = "  OVER LIMIT" if size and size >= MAX_BYTES * 0.97 else ""
            if flag:
                over.append(item["id"])
            shown = f"{size / 1e9:6.2f} GB" if size else "     ? GB"
            print(f"  {item['id']:24} z{recipe(item)[1]:<2} {shown}{flag}")
        total = sum(s for s in sizes.values() if s)
        print(f"About {total / 1e9:.0f} GB to build and upload.")
        if over:
            print(f"Too close to the {MAX_BYTES / 1e9:.2f} GB limit: {', '.join(over)}")
            return 1
        return 0

    workdir = Path(tempfile.mkdtemp(prefix="almanac-maps-"))
    built: list[tuple[str, int]] = []
    failed: list[tuple[str, str]] = []
    started = time.time()
    try:
        with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
            futures = {pool.submit(build_pack, i, args, source, workdir, data): i for i in todo}
            for n, future in enumerate(as_completed(futures), 1):
                ident = futures[future]["id"]
                try:
                    built.append(future.result())
                    log(f"[{n}/{len(todo)}] {ident} ok")
                except subprocess.CalledProcessError as e:
                    failed.append((ident, (e.stderr or str(e)).strip()[-400:]))
                    log(f"[{n}/{len(todo)}] {ident} FAILED: {failed[-1][1]}")
                except Exception as e:
                    failed.append((ident, str(e)))
                    log(f"[{n}/{len(todo)}] {ident} FAILED: {e}")
    finally:
        shutil.rmtree(workdir, ignore_errors=True)

    minutes = int((time.time() - started) / 60)
    print(f"\nBuilt {len(built)} packs ({sum(s for _, s in built) / 1e9:.1f} GB) in {minutes} min; "
          f"{len(items) - len(todo)} were up to date; {len(failed)} failed.")
    for ident, why in failed:
        print(f"  {ident}: {why}")
    if failed:
        print("Fix the recipes above if they're too big, then run again: finished packs are skipped.")
        return 1
    if uploading:
        print("Next: make catalog-check, then review and commit catalog/catalog.json.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
