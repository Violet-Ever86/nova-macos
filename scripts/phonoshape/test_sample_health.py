import unittest

from sample_health import correction_parts, counts, insert_keys, select, summarize


class HealthTest(unittest.TestCase):
    def test_rounds_do_not_overlap_or_touch_holdout(self):
        rows = [dict(id=str(i), sentence="字"*i, split="eval2", domain="news")
                for i in range(1,10)]
        a = list(select(rows, [3,4], {"1"}))
        rows.append(dict(rows[-1], split="eval3", id="holdout"))
        self.assertEqual(list(select(rows,[3,4,3], {"1"})), a)
        self.assertEqual(len(a),len({r["id"] for r,_ in a}))
        self.assertNotIn("1",[r["id"] for r,_ in a])

    def test_edit_backwards_preserves_offsets(self):
        parts = correction_parts(["ni","hk","ma"], "你好吗","泥好马", ["nir","hkn","mak"])
        self.assertEqual(parts, ["nir/","hk","mak/"])
        self.assertEqual(insert_keys(parts), [*"nihkmak/", *(["{left}"]*6), "r", "/", "{end}", "{space}"])
        self.assertIsNone(correction_parts(["ni"], "你","你们", ["nir"]))

    def test_measure_collateral_separately_from_fixed(self):
        result = counts([dict(original="泥好",target="你好",text="你号",
                              alts=["你好"],jumps=0,events=[])])
        self.assertEqual([result[k] for k in ("targets","fixed","collateral","correct","in_menu")],
                         [1,1,1,0,1])

    def test_early_commit_invalidates_edit(self):
        case = dict(mode="insert", parts=["nir/"], id="test")
        states = [dict(raw="ni",commit="泥"),dict(raw="nir/",top="你",commit=""),
                  dict(raw="",commit="你")]
        with self.assertRaisesRegex(ValueError, "insert"):
            summarize(case,states,None)
