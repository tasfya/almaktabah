# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Merges each text's reviewed <workdir>/<key>/verified.csv into the CSV read by
`programs:apply_matn_pages` (text_key,n,page,verified), refusing pages that go
backwards within a text or fall outside the matn range of texts.tsv.

usage: uv run collect.py <work_root> <out.csv>
"""
import csv
import sys
from pathlib import Path

root, out = Path(sys.argv[1]), sys.argv[2]
params = list(csv.DictReader(open(Path(__file__).with_name("texts.tsv")), delimiter="\t"))
rows, errors = [], []
for p in params:
    key, first, last = p["text_key"], int(p["first_page"]), int(p["last_page"])
    prev = 0
    for r in csv.DictReader(open(root / key / "verified.csv")):
        page = int(r["page"])
        if not first <= page <= last:
            errors.append(f"{key} {r['n']}: page {page} outside {first}..{last}")
        if page < prev:
            errors.append(f"{key} {r['n']}: page {page} before the previous lesson's {prev}")
        prev = page
        rows.append([key, int(r["n"]), page, "yes" if r["verified"].strip() == "yes" else "no"])
if errors:
    sys.exit("\n".join(errors))
with open(out, "w", newline="") as f:
    w = csv.writer(f, lineterminator="\n")
    w.writerow(["text_key", "n", "page", "verified"])
    w.writerows(rows)
print(f"{len(rows)} rows, {sum(r[3] == 'yes' for r in rows)} verified")
