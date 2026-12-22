#!/usr/bin/env python3
"""Strip ANSI/CR from captured TUI output and optionally check line widths."""
import re
import sys

if len(sys.argv) < 3:
    sys.stderr.write("usage: tui_normalize.py IN OUT [--check-width COLS]\n")
    sys.exit(2)

src, dst = sys.argv[1], sys.argv[2]
with open(src, "rb") as fh:
    raw = fh.read().decode("utf-8", "replace")
text = raw.replace("\r", "")
text = re.sub(r"\x1b\[[0-9;?]*[ -/]*[@-~]", "", text)
text = re.sub(r"\x1b\][^\x07]*(?:\x07|\x1b\\)", "", text)
text = text.replace("\x1b", "")
with open(dst, "w", encoding="utf-8") as fh:
    fh.write(text)

if len(sys.argv) >= 5 and sys.argv[3] == "--check-width":
    cols = int(sys.argv[4])
    bad = []
    for i, line in enumerate(text.splitlines(), 1):
        if len(line) > cols:
            bad.append((i, len(line), line))
    if bad:
        for item in bad[:5]:
            sys.stderr.write(f"line {item[0]} width {item[1]} > {cols}: {item[2]}\n")
        sys.exit(1)
