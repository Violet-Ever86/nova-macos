import unittest

from quick import PAIRS, SPECIAL, check, sample


class QuickTest(unittest.TestCase):
    def test_sample_is_paired_by_length_without_holdout(self):
        rows = [dict(id=str(10000+i), split="eval0", domain=str(i//6), sentence="字"*(i%6+1))
                for i in range(72)]
        selected = list(sample(rows, 0))
        extra = [dict(rows[0], id=uid) for uid, *_ in SPECIAL]
        extra.append(dict(rows[0], id="holdout", split="eval3"))
        self.assertEqual(selected, list(sample(reversed(rows+extra), 0)))
        self.assertNotEqual(selected, list(sample(rows, 1)))
        self.assertEqual(len(selected), 36)
        self.assertEqual(len({r["id"] for r, _ in selected}), 36)
        self.assertEqual(len({(r["domain"], (len(r["sentence"])-1)//2) for r, _ in selected}), 36)
        self.assertEqual({pair for _, pair in selected}, set(PAIRS))

    def test_small_domain_does_not_repeat_a_sentence(self):
        with self.assertRaisesRegex(ValueError, "not enough"):
            list(sample([dict(id="1", split="eval1", domain="tiny", sentence="你好")], 42))

    def test_edit_compares_menu_not_reference_accuracy(self):
        c = dict(parts=["ni"], mode="plain", kind="edit", target="泥")
        panel = dict(raw="ni", top="你", alts=["泥"], commit="")
        states = [dict(panel, raw="n"), panel, panel.copy(), dict(panel, raw="", commit="你")]
        self.assertEqual(check(c, states, None)["faults"], [])
        states[-2]["alts"] = []
        self.assertEqual(check(c, states, None)["faults"], ["restore-alts"])
        states[-2]["commit"] = "你"
        self.assertIn("early-edit-commit", check(c, states, None)["faults"])
