#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# ///
"""Builds arabic_fixes.tsv from a word-frequency list of the site's own text.

  scripts/transcribe/build_fixes.py tmp/transcribe/lexicon.tsv

The list is "word<TAB>count" lines, exported from production's rich texts and
ElevenLabs transcripts (see README). Each output line is a bare spelling and the
hamza spelling that replaces it.
"""

import sys

import arabic_fix

counts = {}
for line in open(sys.argv[1], encoding="utf-8"):
    word, n = line.rstrip("\n").split("\t")
    counts[word] = int(n)

table = arabic_fix.build(counts)
arabic_fix.FIXES_FILE.write_text("".join(f"{bare}\t{fixed}\n" for bare, fixed in sorted(table.items())), encoding="utf-8")
print(f"{len(table)} repairs written to {arabic_fix.FIXES_FILE}")
