"""Restores the hamza a machine transcript drops at the start of a word.

The model sometimes writes الى for إلى or او for أو. Search already folds
those, but readers see the text. Only that one mistake is repaired: a bare ا
at the start of a word, or right after an attached particle or the article
(والى, بالانسان), becomes the hamza or madda form, and only where the site's
own text spells the word that way overwhelmingly (FIXES_FILE, built by
build_fixes.py from production text).

Everything else is left alone on purpose, because a frequency table cannot
tell real words apart: a word that already carries أ/إ/آ (كأن is not كان), ة
against ه (كتابة is not كتابه), and an alef inside the word (سال is not سأل).
"""

import hashlib
import pathlib
import re

FIXES_FILE = pathlib.Path(__file__).with_name("arabic_fixes.tsv")
MIN_COUNT = 10      # the hamza spelling must be this common in the site's text
MIN_SHARE = 0.9     # ... and take this share of all spellings of the word
MIN_LENGTH = 2

HAMZA_ALEFS = "أإآ"
# Bare spellings that are words in their own right: فان (perishing), the
# imperatives اعلم / اخرج / انزل / احمده (hamzat al-wasl), اما (also إما), and ال
# (a split-off article far more often than آل), امنا (أمنا, آمنا), انس (أنس,
# إنس) and ات (a fragment, or the imperative ائت).
AMBIGUOUS = {"ال", "ات", "فان", "اعلم", "اخرج", "انزل", "احمده", "اما", "امنا", "انس"}
# A stem of alef and three letters is also the spelling of a first-form
# imperative, which is correct without hamza (اللهم اشهد, احذر, اعمل): only
# these, checked by hand, cannot be one. Pronouns and particles, plurals and
# nouns, elatives, first-person forms of hollow verbs (an imperative there is
# short: قل), and verbs ending in ى.
SAFE_SHORT_STEMS = set("""
ايها اليه اليك انما ايضا اياه اياك انتم اليس افلا افلم اولم ايما ايهم ايكم انهم اننا انني انها اهلا
ايام امور ايات اخرى احدا احدى اولى اولي اولا اولو اوله امته امتي امتك اهله اهلك امير اجرا اجرة
اربع اسفل ابيه ابيك ابوك ابوه اخيه اخيك اخاه اخاك اخوك ائمة اشهر اداب انثى ايدي اثار اناس الفا
اسوة الها الهة اصلا ادلة اسرة امان اثمة اذية اصبع انفس اباء اناث اثام ازار اوان اكلة امين اجور
اثيم اخرة افات ايوب اخوف اهون احوج
اكبر اعظم افضل اكثر احسن اصدق اقرب ارضى اشرف اعلى ابعد اطيب اعمى اجمل ادنى اقصر اقوى ازكى اصغر
اسهل اقبح ارجى ايسر ابغض اثقل ابيض احمر اسود اقصى انبل
اقول اكون اريد اخاف اتوب اصوم اعوذ ادعو ارجو اجيب
اعطى اهدى اوصى اخشى ابقى القى اوحى اضحى اغنى احيا
""".split())
# What may come before a word's own first letter.
PREFIXES = {"", "و", "ف", "ب", "ك", "ل", "ال", "وال", "فال", "بال", "كال", "لل", "وب", "فب", "ول", "فل"}

_FOLD = str.maketrans("أإآٱ", "اااا")
_WORD = re.compile(r"[ء-يً-ْٰ]+")
_DIACRITIC = re.compile(r"[ً-ْٰ]")


def key(word):
    return word.translate(_FOLD)


def stem(bare, spelled):
    """The word after its prefix, when `spelled` is `bare` with hamza restored at its start only."""
    if len(bare) != len(spelled) or len(bare) < MIN_LENGTH or any(c in bare for c in HAMZA_ALEFS):
        return None
    diffs = [i for i, (a, b) in enumerate(zip(bare, spelled)) if a != b]
    if len(diffs) == 1 and bare[diffs[0]] == "ا" and spelled[:diffs[0]] in PREFIXES:
        return bare[diffs[0]:]
    return None


def repairs(bare, spelled):
    word = stem(bare, spelled)
    if not word or word in AMBIGUOUS or bare in AMBIGUOUS:
        return False
    # Forms VIII and X are written with a plain alef (احتسب, استغفر).
    if word.startswith("است") or (len(word) >= 5 and word[2] == "ت"):
        return False
    return len(word) != 4 or word in SAFE_SHORT_STEMS


def build(counts):
    """counts: {spelling: n} -> {bare spelling: spelling with hamza}."""
    groups = {}
    for word, n in counts.items():
        groups.setdefault(key(word), {})[word] = n
    table = {}
    for spellings in groups.values():
        total = sum(spellings.values())
        best, n = max(spellings.items(), key=lambda item: item[1])
        if n < MIN_COUNT or n / total < MIN_SHARE:
            continue
        # The bare spelling the model would write, whether or not the site
        # ever wrote it: the hamza alef at the word's start made plain.
        bare = next((best[:i] + "ا" + best[i + 1:] for i, c in enumerate(best) if c in HAMZA_ALEFS), None)
        if bare and repairs(bare, best):
            table[bare] = best
    return table


def version(path=FIXES_FILE):
    """Identifies the table and the rules together: both decide what is repaired."""
    digest = hashlib.sha256(path.read_bytes() + pathlib.Path(__file__).read_bytes())
    return digest.hexdigest()[:12]


def load(path=FIXES_FILE):
    return dict(line.split("\t") for line in path.read_text(encoding="utf-8").splitlines() if line)


def fix_word(word, table):
    if _DIACRITIC.search(word):
        return word
    return table.get(word, word)


def fix(text, table):
    text = text.replace("ٱ", "ا").replace("ـ", "")
    return _WORD.sub(lambda m: fix_word(m.group(0), table), text)
