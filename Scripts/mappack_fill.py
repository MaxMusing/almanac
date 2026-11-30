#!/usr/bin/env python3
"""Fill in `bytes` and `map.indexSha256` for catalog map packs that don't have them yet, by
planning each pack exactly as the app does (Scripts/mappack.sh plan, which needs Swift, so a Mac).
Writes catalog/catalog.json in place after every pack, so it can be stopped and run again.

    Scripts/mappack-fill.sh                 # every pack missing bytes or indexSha256
    Scripts/mappack-fill.sh --only map-de,map-fr-north
    Scripts/mappack-fill.sh --verify        # re-plan packs that are filled in and report mismatches
    Scripts/mappack-fill.sh --jobs 2
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "catalog" / "catalog.json"
MAPPACK = ROOT / "Scripts" / "mappack.sh"


def plan(pack: dict) -> tuple[int, str]:
    extract = pack["map"]["extract"]
    bbox = ",".join(repr(float(v)) for v in extract["bbox"])
    out = subprocess.run(
        [str(MAPPACK), "plan", pack["map"]["url"], bbox, str(extract["maxzoom"])],
        check=True, capture_output=True, text=True,
    ).stdout
    values = dict(line.split(" ", 1) for line in out.splitlines() if " " in line)
    return int(values["bytes"]), values["indexSha256"].strip()


def save(data: dict) -> None:
    tmp = CATALOG.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    tmp.replace(CATALOG)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--only", default="", help="comma-separated pack ids")
    parser.add_argument("--verify", action="store_true", help="re-plan filled-in packs and compare")
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()

    data = json.loads(CATALOG.read_text())
    only = {i for i in args.only.split(",") if i}
    packs = [i for i in data["library"] if i.get("source") == "pmtiles" and (i.get("map") or {}).get("extract")]
    if only:
        packs = [p for p in packs if p["id"] in only]
    elif args.verify:
        packs = [p for p in packs if p.get("bytes") and p["map"].get("indexSha256")]
    else:
        packs = [p for p in packs if not p.get("bytes") or not p["map"].get("indexSha256")]
    if not packs:
        print("Every map pack has bytes and indexSha256.")
        return 0

    # Build the tool once before planning in parallel.
    subprocess.run([str(MAPPACK)], capture_output=True)
    print(f"Planning {len(packs)} map packs, {args.jobs} at a time…")
    lock = threading.Lock()
    failures: list[str] = []
    with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        futures = {pool.submit(plan, p): p for p in packs}
        for n, future in enumerate(as_completed(futures), 1):
            pack = futures[future]
            try:
                size, index = future.result()
            except subprocess.CalledProcessError as e:
                failures.append(pack["id"])
                print(f"[{n}/{len(packs)}] {pack['id']}: FAILED {e.stderr.strip()[-300:]}", flush=True)
                continue
            with lock:
                if args.verify and not only:
                    same = pack["bytes"] == size and pack["map"]["indexSha256"] == index
                    if not same:
                        failures.append(pack["id"])
                    print(f"[{n}/{len(packs)}] {pack['id']}: {'ok' if same else f'MISMATCH {size} {index}'}", flush=True)
                    continue
                pack["bytes"] = size
                pack["map"]["indexSha256"] = index
                save(data)
            print(f"[{n}/{len(packs)}] {pack['id']}: {size / 1e9:.2f} GB", flush=True)
    if failures:
        print(f"\n{len(failures)} failed: {', '.join(failures)} (run again to retry)")
        return 1
    print("\nDone. Now run: make catalog-check")
    return 0


if __name__ == "__main__":
    sys.exit(main())
