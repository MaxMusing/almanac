#!/usr/bin/env python3
"""Check that every answer in an agent-eval run (Scripts/agent-eval.sh) cites the Library:
at least one source chip and at least one inline [n] marker in the answer. Made for the
practical-questions set Scripts/agent_eval_citations.json, whose questions should all be
answered from the Library. Prints one row per question and exits 1 if any isn't cited.

    EVAL_QUESTIONS=Scripts/agent_eval_citations.json Scripts/agent-eval.sh <out-dir>
    Scripts/agent_eval_cited.py <out-dir> [--questions Scripts/agent_eval_citations.json]

A question's optional "expect" lists article titles that answer it; the "article" column
says whether a chip is one of them (informational: what a Library holds varies).
"""
import json
import os
import re
import sys

MARKER = re.compile(r"\[\d{1,2}\]")


def load(path):
    if os.path.isdir(path):
        path = os.path.join(path, "results.json")
    with open(path) as f:
        return json.load(f)


def main(argv):
    args = [a for a in argv if not a.startswith("--")]
    questions = os.path.join(os.path.dirname(os.path.abspath(__file__)), "agent_eval_citations.json")
    if "--questions" in argv:
        questions = argv[argv.index("--questions") + 1]
        args.remove(questions)
    if not args:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    expected = {}
    if os.path.exists(questions):
        expected = {q["id"]: q.get("expect") or [] for q in load(questions)}

    failed = 0
    for run in args:
        results = load(run)
        print(f"## {run}\n")
        print("| id | question | searched | chips | markers | article | cited |")
        print("|---|---|---|---|---|---|---|")
        for r in results:
            chips = r.get("chips") or []
            markers = len(MARKER.findall(r.get("answer") or ""))
            ok = bool(chips) and markers > 0
            failed += not ok
            titles = [c["title"] for c in chips]
            expect = [t.lower() for t in expected.get(r["id"], [])]
            article = "–" if not expect else ("yes" if any(t.lower() in expect for t in titles) else "no")
            shown = ", ".join(titles) or "none"
            print(
                f"| {r['id']} | {r['question']} | {'yes' if r.get('searched') else 'no'} | {len(chips)} ({shown}) "
                f"| {markers} | {article} | {'PASS' if ok else 'FAIL'} |"
            )
        print()
    total = sum(len(load(run)) for run in args)
    print(f"{total - failed}/{total} cited")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
