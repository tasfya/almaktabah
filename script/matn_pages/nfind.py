# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Lists the OCR pages whose normalised text contains each phrase (a review aid).

usage: uv run nfind.py <ocr_dir> <phrase>...
"""
import re
import sys
from pathlib import Path

MARKS = re.compile(r"[ـً-ٰٟ]")
FOLD = str.maketrans("أإآٱىة", "اااايه")


def norm(text):
    return re.sub(r"\s+", " ", MARKS.sub("", text).translate(FOLD))


pages = {int(f.stem[1:]): norm(f.read_text()) for f in Path(sys.argv[1]).glob("p*.txt")}
for phrase in sys.argv[2:]:
    print(phrase, sorted(p for p, t in pages.items() if norm(phrase) in t))
