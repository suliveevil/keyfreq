#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Keep the code anchors in the documentation honest.

`docs/state-machines.md` and `verify/README.md` cite functions as
`name`（NNN）, where NNN is the line the definition starts on.  The number is
right on the day it is written and silently wrong after the next edit above
it: a reader who follows it lands in the middle of an unrelated function.
Every anchor is therefore re-derived from the working tree instead of trusted.

    python3 verify/py/check_anchors.py          # report; exit 1 when stale
    python3 verify/py/check_anchors.py --fix    # rewrite the numbers in place

Only two rules decide a match: a definition is `(defun NAME ...` -- or
`define-minor-mode`, `defmacro`, `defsubst`, `cl-defun`, `cl-defmacro` -- in
`keyfreq.el`, and a `function NAME(...)` or `NAME = function` assignment in
`script.js`.  A name that matches nothing is reported, never guessed: a
renamed function must be fixed by hand, not have its number "corrected".

On the lines that carry anchors (`代码锚点：`), every backticked symbol is also
required to resolve, so a function that was renamed or deleted is caught even
when its number was removed with it.

No third-party packages.  Python 3.8+.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

DOCUMENTS = ("docs/state-machines.md", "verify/README.md")

ELISP_TEMPLATE = (
    r"^\s*\((?:defun|define-minor-mode|defmacro|defsubst|cl-defun|cl-defmacro)"
    r"\s+{name}(?=[\s)]|$)"
)
JS_TEMPLATES = (
    r"^\s*function\s+{name}\s*\(",
    r"^\s*(?:const|let|var)\s+{name}\s*=\s*(?:async\s+)?function\b",
)

SOURCES = (
    ("keyfreq.el", (ELISP_TEMPLATE,)),
    ("script.js", JS_TEMPLATES),
)

# `name`（123） and `name` (123): both spellings appear in the two documents.
ANCHOR = re.compile(r"`([A-Za-z][\w.:-]*)`\s*[（(](\d+)[）)]")
BACKTICK = re.compile(r"`([A-Za-z][\w.:-]*)`")
ANCHOR_LINE = "代码锚点"
FILE_TOKENS = frozenset(name for name, _ in SOURCES)

_located = {}


def locate(name):
    """Return the 1-based line where NAME is defined, or None."""
    if name in _located:
        return _located[name]
    for source, templates in SOURCES:
        lines = (ROOT / source).read_text(encoding="utf-8").splitlines()
        patterns = [re.compile(template.format(name=re.escape(name)))
                    for template in templates]
        for number, line in enumerate(lines, 1):
            if any(pattern.match(line) for pattern in patterns):
                _located[name] = number
                return number
    _located[name] = None
    return None


def lines_of(document):
    return (ROOT / document).read_text(encoding="utf-8").splitlines()


def anchor_pairs(document):
    """Yield (LINENO, NAME, CITED) for every anchored citation."""
    for number, line in enumerate(lines_of(document), 1):
        for match in ANCHOR.finditer(line):
            yield number, match.group(1), int(match.group(2))


def unnamed_symbols(document):
    """Yield (LINENO, NAME) for backticked names on anchor lines."""
    for number, line in enumerate(lines_of(document), 1):
        if not line.lstrip().startswith(ANCHOR_LINE):
            continue
        for match in BACKTICK.finditer(line):
            name = match.group(1)
            if name in FILE_TOKENS:
                continue
            if ANCHOR.match(line[match.start():]):
                continue          # carries its number; checked as a pair
            yield number, name


def report():
    stale, unknown, missing = [], [], []
    for document in DOCUMENTS:
        for number, name, cited in anchor_pairs(document):
            actual = locate(name)
            if actual is None:
                unknown.append((document, number, name))
            elif actual != cited:
                stale.append((document, number, name, cited, actual))
        for number, name in unnamed_symbols(document):
            if locate(name) is None:
                missing.append((document, number, name))
    return stale, unknown, missing


def fix():
    fixed = 0
    for document in DOCUMENTS:
        lines = lines_of(document)
        out = []
        for number, line in enumerate(lines, 1):
            def repl(match, number=number):
                nonlocal fixed
                name, cited = match.group(1), int(match.group(2))
                actual = locate(name)
                if actual is None or actual == cited:
                    return match.group(0)
                fixed += 1
                print("%s:%d %s %d -> %d" % (document, number, name, cited, actual))
                text = match.group(0)
                offset = match.start(2) - match.start(0)
                return text[:offset] + str(actual) + text[offset + len(str(cited)):]
            out.append(ANCHOR.sub(repl, line))
        (ROOT / document).write_text("\n".join(out) + "\n", encoding="utf-8")
    return fixed


def main(argv):
    if "--fix" in argv[1:]:
        print("rewriting stale anchors")
        print("rewrote %d numbers" % fix())
        stale, unknown, missing = report()
    else:
        stale, unknown, missing = report()

    for document, number, name, cited, actual in stale:
        print("%s:%d %s: cited %d, actual %d" % (document, number, name, cited, actual))
    for document, number, name in unknown:
        print("%s:%d %s: no definition found" % (document, number, name))
    for document, number, name in missing:
        print("%s:%d %s: named but not defined" % (document, number, name))

    total = sum(1 for document in DOCUMENTS for _ in anchor_pairs(document))
    print("%d anchors in %d documents, %d stale, %d unknown, %d unnamed"
          % (total, len(DOCUMENTS), len(stale), len(unknown), len(missing)))
    return 1 if (stale or unknown or missing) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
