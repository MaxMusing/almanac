#!/usr/bin/env python3
"""Accessibility rule that swift-format can't check (run by `make lint` via check-a11y.sh).

Icons are hidden from VoiceOver (`Icon` is `accessibilityHidden`, and a bare symbol reads as its
symbol name), so a `Button` or `Menu` whose label is only an icon needs an `.accessibilityLabel`
in its modifier chain. `.help` alone is a tooltip, not a name. `IconButton` sets one itself.

The check reads the label closure of every `Button { … } label: { … }`, `Button(action: …) { … }`
and `Menu { … } label: { … }`. Labels with any `Text` or `Label`, or with caller-supplied
content, count as named.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
START = re.compile(r"\b(Button|Menu)\s*(\(action:[^{]*\))?\s*\{")
ICON = re.compile(r"\b(Icon|Image)\s*\(")
# Generic content passed in by the caller (`content()`, `configuration.label`) carries its own text.
NAMED = re.compile(r"\b(Text|Label|TextField)\s*\(|\bcontent\(\)|\.label\b")


def blank_strings_and_comments(src: str) -> str:
    """Same length as `src`, with string contents and comments replaced by spaces."""
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i))
            i = j
        elif src.startswith('"""', i):
            j = src.find('"""', i + 3)
            j = n if j < 0 else j + 3
            out.append('"' + re.sub(r"[^\n]", " ", src[i + 1 : j - 1]) + '"')
            i = j
        elif c == '"':
            j = i + 1
            while j < n and src[j] != '"' and src[j] != "\n":
                j += 2 if src[j] == "\\" else 1
            out.append('"' + " " * (j - i - 1) + '"')
            i = j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)[:n]


def closing(code: str, open_index: int) -> int:
    """Index of the brace or paren that closes the one at `open_index`."""
    pairs = {"{": "}", "(": ")", "[": "]"}
    stack = [code[open_index]]
    i = open_index + 1
    while i < len(code) and stack:
        c = code[i]
        if c in pairs:
            stack.append(c)
        elif c in pairs.values():
            stack.pop()
        i += 1
    return i - 1


def modifier_chain(code: str, after: int) -> str:
    """The `.modifier(…)` lines that follow position `after`."""
    i = after + 1
    chain = []
    while True:
        m = re.compile(r"\s*\.").match(code, i)
        if not m:
            break
        j = m.end()
        while j < len(code) and code[j] not in "\n({":
            j += 1
        while j < len(code) and code[j] in "({":
            j = closing(code, j) + 1
            k = j
            while k < len(code) and code[k] in " \t":
                k += 1
            if code.startswith("{", k):
                j = k
        chain.append(code[i:j])
        i = j
    return "".join(chain)


def check(path: pathlib.Path) -> list[str]:
    src = path.read_text()
    code = blank_strings_and_comments(src)
    problems = []
    for m in START.finditer(code):
        body_open = m.end() - 1
        body_close = closing(code, body_open)
        if m.group(2):  # Button(action: …) { label }
            label_open, label_close = body_open, body_close
        else:
            rest = re.compile(r"\s*label:\s*\{").match(code, body_close + 1)
            if not rest:
                continue
            label_open = rest.end() - 1
            label_close = closing(code, label_open)
        label = code[label_open + 1 : label_close]
        if not ICON.search(label) or NAMED.search(label):
            continue
        if ".accessibilityLabel(" in modifier_chain(code, label_close):
            continue
        line = src.count("\n", 0, m.start()) + 1
        problems.append(f"{path.relative_to(ROOT)}:{line}: icon-only {m.group(1)} has no .accessibilityLabel")
    return problems


def main() -> int:
    files = sorted((ROOT / "Almanac").rglob("*.swift"))
    problems = [p for f in files for p in check(f)]
    if problems:
        print("Accessibility: icon-only buttons need .accessibilityLabel (VoiceOver can't read the icon).")
        for p in problems:
            print("  " + p)
        return 1
    print("Accessibility rules: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
