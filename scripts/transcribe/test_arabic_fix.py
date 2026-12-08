import pathlib
import tempfile
import unittest

import arabic_fix

COUNTS = {
    "إلى": 900, "الى": 20, "أو": 500, "او": 10, "الإنسان": 100, "الانسان": 5,
    "كان": 900, "كأن": 50, "كتابه": 300, "ال": 3, "آل": 100, "كتابة": 40, "سأل": 100, "سال": 3,
    "أشهد": 900, "اشهد": 20, "أحذر": 300, "أحتسب": 200, "وأنزل": 200, "وآل": 300, "أكبر": 900,
    "فإن": 900, "فان": 30, "أعلم": 300, "اعلم": 10, "إن": 500, "أن": 600, "ان": 50,
}


class ArabicFixTest(unittest.TestCase):
    def setUp(self):
        self.table = arabic_fix.build(COUNTS)

    def test_restores_initial_hamza(self):
        self.assertEqual(arabic_fix.fix("رجع الى البيت او المسجد", self.table), "رجع إلى البيت أو المسجد")

    def test_restores_hamza_after_article(self):
        self.assertEqual(arabic_fix.fix("الانسان", self.table), "الإنسان")

    def test_keeps_real_words(self):
        for word in ["اشهد", "واشهد", "احذر", "احتسب", "وانزل", "وال", "ال", "كأن", "كتابة", "كتابه", "سال", "ان", "فان", "اعلم"]:
            self.assertEqual(arabic_fix.fix(word, self.table), word, word)

    def test_repairs_a_safe_short_stem(self):
        self.assertEqual(arabic_fix.fix("الله اكبر", self.table), "الله أكبر")

    def test_keeps_words_with_diacritics(self):
        self.assertEqual(arabic_fix.fix("الَى", self.table), "الَى")

    def test_folds_wasla_and_tatweel(self):
        self.assertEqual(arabic_fix.fix("ٱلحمد للـه", self.table), "الحمد لله")

    def test_leaves_other_text_alone(self):
        self.assertEqual(arabic_fix.fix("Q: 3 الى؟", self.table), "Q: 3 إلى؟")

    def test_shipped_table(self):
        table = arabic_fix.load()
        self.assertEqual(table["الى"], "إلى")
        for word in arabic_fix.AMBIGUOUS | {"كأن", "كان", "ان", "سال"}:
            self.assertNotIn(word, table)
        for bare, fixed in table.items():
            self.assertTrue(arabic_fix.repairs(bare, fixed), (bare, fixed))
        for word in ["اشهد", "احذر", "اعرف", "اعمل", "ابعث", "املك", "احمد", "اقبل", "احتسب", "اثنى",
                     "وال", "واخرج", "وانزل", "فانزل", "وانس", "اللهم"]:
            self.assertNotIn(word, table)

    def test_version_changes_with_the_table(self):
        with tempfile.TemporaryDirectory() as d:
            path = pathlib.Path(d, "fixes.tsv")
            path.write_text("الى\tإلى\n", encoding="utf-8")
            before = arabic_fix.version(path)
            self.assertEqual(arabic_fix.version(path), before)
            path.write_text("او\tأو\n", encoding="utf-8")
            self.assertNotEqual(arabic_fix.version(path), before)


if __name__ == "__main__":
    unittest.main()
