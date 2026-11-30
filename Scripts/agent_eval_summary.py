#!/usr/bin/env python3
"""Summarise one or more agent-eval runs (Scripts/agent-eval.sh): per-category medians of
time to first words and total time, search decisions, chips, and prefill work.

    Scripts/agent_eval_summary.py <run-dir-or-results.json> [more runs…]
"""
import json
import os
import statistics
import sys

CATEGORIES = [("factual", "Factual"), ("multi-hop", "Multi-hop"), ("small talk", "Small talk"), ("outside", "Outside the Library")]


def load(path):
    if os.path.isdir(path):
        path = os.path.join(path, "results.json")
    with open(path) as f:
        return json.load(f)


def med(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


def fmt(v, unit=" s"):
    return "–" if v is None else f"{v:.1f}{unit}"


def summarise(name, results):
    print(f"## {name}\n")
    print("| Category | n | First words (median) | Total (median) | Searched | Prefilled tokens (median) | Passes (median) |")
    print("|---|---|---|---|---|---|---|")
    groups = [(label, [r for r in results if r["kind"] == kind]) for kind, label in CATEGORIES]
    groups.append(("Factual + multi-hop", [r for r in results if r["kind"] in ("factual", "multi-hop")]))
    for label, rs in groups:
        if not rs:
            continue
        prefilled = [sum(p["promptTokens"] - (p.get("cachedPromptTokens") or 0) for p in r.get("passes") or []) for r in rs]
        print(
            f"| {label} | {len(rs)} | {fmt(med([r.get('firstTextSeconds') for r in rs]))} | {fmt(med([r['totalSeconds'] for r in rs]))} "
            f"| {sum(r['searched'] for r in rs)}/{len(rs)} | {med(prefilled):.0f} | {med([len(r.get('passes') or []) for r in rs]):.0f} |"
        )
    print()
    print("| id | searched | queries | first | total | chips | unknown ids | dropped |")
    print("|---|---|---|---|---|---|---|---|")
    for r in results:
        chips = ", ".join(f"[{c['index']}] {c['title']}" for c in r["chips"])
        queries = ", ".join(f"“{q}”" for q in r["queries"])
        print(
            f"| {r['id']} | {'yes' if r['searched'] else 'no'} | {queries} | {fmt(r.get('firstTextSeconds'))} | {fmt(r['totalSeconds'])} "
            f"| {chips} | {', '.join(map(str, r['unknownMarkers']))} | {len(r['droppedCitations'])} |"
        )
    passes = [p for r in results for p in r.get("passes") or []]
    fresh = [p for p in passes if p["promptTokens"] - (p.get("cachedPromptTokens") or 0) > 200 and p["promptSeconds"] > 0]
    decode = [p for p in passes if p["generatedTokens"] > 50 and p["generateSeconds"] > 0]
    if fresh:
        rate = med([(p["promptTokens"] - (p.get("cachedPromptTokens") or 0)) / p["promptSeconds"] for p in fresh])
        print(f"\nPrefill rate (median, passes over 200 new tokens): {rate:.0f} tok/s")
    if decode:
        print(f"Decode rate (median, passes over 50 tokens): {med([p['generatedTokens'] / p['generateSeconds'] for p in decode]):.1f} tok/s")
    print()


for arg in sys.argv[1:]:
    summarise(arg, load(arg))
