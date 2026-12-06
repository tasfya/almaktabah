# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Locate, for each lesson, the matn page where its explanation starts.

Reads <workdir>/ocr/p<N>.txt (ocr.sh), <workdir>/transcripts/<n>.json (transcribe.py)
and <workdir>/lessons.tsv (fetch.sh); writes <workdir>/pages.csv with a proposed
page, its score, the runner-up and flags for review. Only pages first..last (the
matn itself, without front matter or index) are candidates; lines matching
header_regex (the running header) are dropped before scoring.

usage: uv run match.py <workdir> <first_page> <last_page> [header_regex]
"""
import csv, json, math, re, sys
from difflib import SequenceMatcher
from pathlib import Path

MARKS = re.compile(r"[ـً-ٰٟ]")
FOLD = str.maketrans("أإآٱىة", "اااايه")
WORD = re.compile(r"[ء-ي]{2,}")
OPENING_END = re.compile(r"اما بعد|وبعد|اجمعين")
QUERY_TOKENS = 40
HEADING_BONUS = 0.6
HEADING_MIN = 0.55
LOW_SCORE, LOW_MARGIN = 0.35, 0.08
HEADER_LINES = 2


def norm(text):
    text = MARKS.sub("", text).translate(FOLD)
    text = text.replace("لا", "لا").replace("ﻻ", "لا")
    return text


def tokens(text):
    return WORD.findall(norm(text))


def load_pages(ocr_dir, first, last, header):
    pages = {}
    for f in Path(ocr_dir).glob("p*.txt"):
        n = int(f.stem[1:])
        if first <= n <= last:
            lines = f.read_text().splitlines()
            if header:
                # The running header sits in the first lines; a chapter heading lower down may share its words.
                lines = [l for i, l in enumerate(lines) if i >= HEADER_LINES or not re.search(header, l)]
            pages[n] = "\n".join(lines)
    return dict(sorted(pages.items()))


def headings(text):
    """Heading lines ("(12) باب ..."), as normalized letters after the word باب; OCR often reads it ياب."""
    out = []
    for line in text.splitlines():
        m = re.search(r"[بي]اب(.*)", line)
        if m and m.start() <= 12:
            out.append(" ".join(tokens(m.group(1))))
    return out


def heading_similarity(spoken, page_heads):
    if not spoken:
        return 0.0
    best = 0.0
    for h in page_heads:
        h = h[: len(spoken) + 5]
        best = max(best, SequenceMatcher(None, spoken, h, autojunk=False).ratio())
    return best


def query_of(segments):
    text = " ".join(s["text"] for s in segments if s["start"] < 240)
    n = norm(text)
    # The opening praise ends with "... وأصحابه أجمعين" and/or "أما بعد"; cut after the last of them.
    ends = list(OPENING_END.finditer(n[:600]))
    if ends:
        n = n[ends[-1].end():]
    toks = WORD.findall(n)
    # Skip the attribution formula ("يقول شيخ الإسلام ... في كتابه التوحيد الذي هو حق الله على العبيد").
    if "العبيد" in toks[:40]:
        toks = toks[toks.index("العبيد") + 1:]
    elif "رحمه" in toks[:20]:
        # Other texts: "قال شيخ الإسلام ... رحمه الله تعالى [وغفر له وللشارح والسامعين] [في كتابه <title>]".
        toks = toks[toks.index("رحمه") + 1:]
        while toks and toks[0] in ("الله", "تعالي"):
            toks = toks[1:]
        if toks[:1] == ["وغفر"]:
            end = next((i for i, t in enumerate(toks[:10]) if "سامعين" in t), None)
            if end is not None:
                toks = toks[end + 1:]
        if "كتابه" in toks[:2]:
            toks = toks[toks.index("كتابه") + 3:]
    # The heading the reader recites comes right after "باب"; anchor on its first occurrence when early.
    if "باب" in toks[:60]:
        i = toks.index("باب")
        toks = toks[i:]
    while toks and toks[0] in ("قال", "نعم", "رحمه", "الله", "تعالي"):
        toks = toks[1:]
    return toks[:QUERY_TOKENS]


MARKERS = re.compile(r"باب|قال شيخ الاسلام|قال المصنف|قال رحمه|يقول شيخ الاسلام|يقول المصنف|يقول الامام|قال الامام")


def recites(segments):
    return bool(MARKERS.search(norm(" ".join(s["text"] for s in segments if s["start"] < 120))))


def bigrams(seq):
    return set(zip(seq, seq[1:]))


def main(workdir, first, last, header=None):
    work = Path(workdir)
    ocr_dir, tr_dir, out_csv = work / "ocr", work / "transcripts", work / "pages.csv"
    pages = load_pages(ocr_dir, int(first), int(last), header)
    page_toks = {p: tokens(t) for p, t in pages.items()}
    page_sets = {p: set(t) for p, t in page_toks.items()}
    page_bi = {p: bigrams(t) for p, t in page_toks.items()}
    page_heads = {p: headings(t) for p, t in pages.items()}
    N = len(pages)
    df = {}
    for s in page_sets.values():
        for t in s:
            df[t] = df.get(t, 0) + 1
    idf = lambda t: math.log((N + 1) / (df.get(t, 0) + 0.5))
    lessons_rows = [l.split("\t") for l in (work / "lessons.tsv").read_text().splitlines()]
    lessons = [r[0] for r in lessons_rows]
    titles = {r[0]: r[2] if len(r) > 2 else "" for r in lessons_rows}
    plist = sorted(pages)
    rows, matrix = [], []
    for n in lessons:
        segs = json.loads((Path(tr_dir) / f"{n}.json").read_text())["segments"]
        q = query_of(segs)
        qset, qbi = set(q), bigrams(q)
        wsum = sum(idf(t) for t in qset) or 1
        spoken = " ".join(q[1:7]) if q and q[0] == "باب" else ""
        scores = []
        for p in plist:
            uni = sum(idf(t) for t in qset & page_sets[p]) / wsum
            bi = len(qbi & page_bi[p]) / len(qbi) if qbi else 0
            s = 0.5 * uni + 0.5 * bi
            hs = heading_similarity(spoken, page_heads[p])
            if hs >= HEADING_MIN:
                s += HEADING_BONUS * hs
            scores.append(s)
        marker = recites(segs)
        if not marker and max(scores) < LOW_SCORE:
            scores = [0.0] * len(scores)  # nothing recited: let the neighbours decide
        matrix.append(scores)
        snippet = " ".join(q)[:60]
        rows.append((n, snippet, marker))

    # Non-decreasing page assignment maximising the total score.
    L, P = len(matrix), len(plist)
    best = [[0.0] * P for _ in range(L)]
    back = [[0] * P for _ in range(L)]
    for j in range(P):
        best[0][j] = matrix[0][j]
    for i in range(1, L):
        run, arg = -1e9, 0
        for j in range(P):
            if best[i - 1][j] > run:
                run, arg = best[i - 1][j], j
            best[i][j] = run + matrix[i][j]
            back[i][j] = arg
    j = max(range(P), key=lambda k: best[L - 1][k])
    chosen = [0] * L
    for i in range(L - 1, -1, -1):
        chosen[i] = j
        j = back[i][j]

    with open(out_csv, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["n", "title", "page", "score", "runner_up_page", "runner_up_score", "argmax_page", "flag", "matched_snippet"])
        for i, (n, snippet, marker) in enumerate(rows):
            sc = matrix[i]
            c = chosen[i]
            if not any(sc):
                c = chosen[i - 1] if i else 0
                w.writerow([n, titles.get(n, ""), plist[c], "0.00", "", "", "", "no_recitation;rule_assigned", snippet])
                continue
            order = sorted(range(P), key=lambda k: -sc[k])
            runner = next(k for k in order if abs(plist[k] - plist[c]) > 1)
            flags = []
            if sc[c] < LOW_SCORE:
                flags.append("low_score")
            if sc[c] - sc[runner] < LOW_MARGIN:
                flags.append("close_runner_up")
            if abs(plist[order[0]] - plist[c]) > 1:
                flags.append("dp_overrode_argmax")
            if not marker:
                flags.append("no_marker")
            w.writerow([n, titles.get(n, ""), plist[c], f"{sc[c]:.2f}", plist[runner], f"{sc[runner]:.2f}",
                        plist[order[0]], ";".join(flags), snippet])


if __name__ == "__main__":
    main(*sys.argv[1:])
