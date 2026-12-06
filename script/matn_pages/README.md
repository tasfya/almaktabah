# Matn page per lesson

Finds, for each lesson of an imported program, the page of its matn PDF where the
lesson starts, and produces the reviewed CSV that `programs:apply_matn_pages` loads
into `program_items.matn_page`.

Lessons carry no "start point", so the page comes from the audio: near the start of
each lesson a reader recites the passage being explained. The pipeline transcribes
the first 4 minutes, OCRs the matn, and matches the two. The matcher is a proposal
only; every row is then checked against the page image.

Never run any step on the hidden transcript books («تفريغ»): `sources.rb` does not
look them up and nothing here reads them. Rough transcripts stay in `.tmp/`; they
are never written to the database (`lessons.transcription_json` is public).

Tools: `uv`, `ffmpeg`, `curl`, poppler (`pdfinfo`, `pdftoppm`), `tesseract` with the
`ara` language. Wrap the long steps in a memory limit on shared machines.

## Steps

```sh
W=.tmp/matn_pages/work

# 1. Matn PDF URL and lesson audio URLs, resolved through the import records
#    (read-only; run on the environment that holds the program).
bin/rails runner script/matn_pages/sources.rb data/imports/<program>/manifest.json > .tmp/matn_pages/sources.tsv

# 2. Per text: download the matn and the first 4 minutes of each lesson, then OCR.
script/matn_pages/fetch.sh .tmp/matn_pages/sources.tsv <text_key> $W/<text_key>
script/matn_pages/ocr.sh $W/<text_key>/matn.pdf $W/<text_key>/ocr

# 3. Rough transcripts (CPU, about 40 s per lesson with large-v3-turbo).
uv run script/matn_pages/transcribe.py large-v3-turbo $W/<text_key>/transcripts $W/<text_key>/audio/*.wav

# 4. Proposed pages: the matn's page range and running-header pattern are in texts.tsv.
uv run script/matn_pages/match.py $W/<text_key> <first_page> <last_page> '<header_regex>'
#    -> $W/<text_key>/pages.csv (page, score, runner-up, flags)

# 5. Review every row (below), writing $W/<text_key>/verified.csv (n,page,verified,evidence).

# 6. Merge into the program's CSV (checks order and page range).
uv run script/matn_pages/collect.py $W data/imports/<program>/matn_pages.csv
```

Then, after deploy, dry run first (rolled back, prints the counts):
`bin/rails 'programs:apply_matn_pages[data/imports/<program>/matn_pages.csv]'`, then
`DRY_RUN=0 bin/rails 'programs:apply_matn_pages[…]'` to write (add `FORCE=1` to
overwrite pages already set, e.g. by an admin).

## Review

For each lesson, read the start of its transcript, find the first words of the
recited passage, and look for them on the proposed page's image and its neighbours
(`pdftoppm -r 60 -gray -png matn.pdf pages/p`; `nfind.py` searches the OCR for
other candidates). Record the page where the recited passage begins, as the PDF
page index (not the number printed on the page), with the words read off the image.
A text's first lesson is often a long introduction that reaches the matn only
after several minutes: transcribe more of it (`ffmpeg -t 720`), or, when the next
lesson is verified past the opening, mark it `yes` on the page where the matn
opens, with that reasoning as evidence. Otherwise write `verified=no` when the
first minutes recite nothing (a recap, a continued topic) or the passage cannot be
found; the applier skips those rows and the learner screen falls back to the
matn's first page.

Texts of 8 pages or fewer get no rows: their first page is the lesson's page.

## texts.tsv

`first_page`..`last_page` is the matn itself, without the publisher's front matter,
introduction or index; `header_regex` matches the running header OCR reads in the
first lines of each page, so it does not count as text.
