import unittest

from recall import diagnose


class RecallTest(unittest.TestCase):
    def test_stages(self):
        for want, stage in [("甲", "hit"), ("乙", "ranking"), ("丙", "snapshot"),
                            ("丁", "snapshot"), ("戊", "dictionary_cut"), ("己", "not_recalled")]:
            result = diagnose({"1": want}, ["1\t甲 丙 戊\t甲 丙"],
                              ["1\tni\t丁\t2\t\t乙\t甲"], ["1\t甲\t\t1,\t"])
            self.assertEqual(result["stages"], {stage: 1})

    def test_wrong_snapshot_or_id(self):
        for trace in ("1\tni\t\t1\t\t乙", "2\tni\t\t1\t\t甲"):
            with self.assertRaises(ValueError):
                diagnose({"1": "甲"}, ["1\t甲\t甲"], [trace], ["1\t甲\t\t1,\t"])

    def test_ninth_is_visible_but_cannot_win(self):
        def run(pick, paths):
            trace = f"1\tni\t壬\t{pick}\t\t" + "\t".join(paths)
            return diagnose({"1": "壬"}, ["1\t甲\t甲"], [trace],
                            [f"1\t{paths[pick-1]}\t\t1,\t"])
        nine = "甲乙丙丁戊己庚辛壬"
        self.assertEqual(run(1, nine)["stages"], {"manual_only": 1})
        for pick, paths in [(9, nine), (1, nine+"癸")]:
            with self.assertRaises(ValueError):
                run(pick, paths)


if __name__ == "__main__":
    unittest.main()
