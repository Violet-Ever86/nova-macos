"""Small aligned streams, independent of the native probe or language model."""

import copy
import unittest

from stability import compare, inspect


def sample():
    raw = "nihkmaaa"
    keys = [*raw, "{bs}", "a", "{space}"]
    tops = ["你", "你", "你", "你好", "你好", "你好吗", "你好吗", "泥好吗啊"]
    states = [dict(key=k, raw=raw[:i], top=top, alts=[], commit="")
              for i, (k, top) in enumerate(zip(raw, tops), 1)]
    states.extend([{**states[-2], "key": "{bs}"}, {**states[-1]},
                   dict(key="{space}", raw="", top="", alts=[], commit=tops[-1])])
    return dict(id="1", sp="zrm", aux="moqi", domain="test", parts=["ni", "hk", "ma", "aa"],
                target="你好吗啊", keys=keys, states=states)


class StabilityTest(unittest.TestCase):
    def test_disappearance_is_not_a_ranking_loss(self):
        row = sample()
        counts, info = inspect(row, "plain")
        self.assertEqual(info["events"], [(4, 1, "lost")])
        self.assertEqual(info["drops"], [4])
        row["states"][-4]["alts"] = [row["target"]]
        counts, info = inspect(row, "plain")
        self.assertEqual((counts["lost"], counts["drops"], counts["retry_changed"]), (1, 0, 1))
        self.assertEqual(counts["back_changed"], 0)

    def test_early_commit_or_wrong_key_fails(self):
        for i, field in [(-4, "commit"), (-3, "raw"), (-2, "key"), (-1, "commit")]:
            row = sample()
            row["states"][i][field] = "bad"
            with self.assertRaises(ValueError):
                inspect(row, "plain")

    def test_paired_deltas_and_unmatched_ids(self):
        a = sample()
        b = copy.deepcopy(a)
        b["states"][-4]["top"] = b["states"][-2]["top"] = b["states"][-1]["commit"] = b["target"]
        report = compare([a], [b], "plain")
        self.assertEqual(report["gains"], ["1"])
        self.assertEqual(report["after"]["lost"], 0)
        self.assertEqual(report["before"]["unique_lost"], 1)
        self.assertEqual(report["before"]["unique_drops"], 1)
        self.assertEqual(report["after"]["unique_recalled"], 1)
        for x, y in [([], []), ([a], []), ([a, a], [b, b]), ([a], [dict(b, id="2")])]:
            with self.assertRaises(ValueError):
                compare(x, y, "plain")

    def test_equal_correction_totals_can_hide_a_regression(self):
        a = sample()
        a["target"] = "泥好吗啊"
        b = copy.deepcopy(a)
        for state in b["states"][:-1]:
            state["top"] = state["top"].replace("你", "泥")
        report = compare([a, dict(b, id="2")], [b, dict(a, id="2")], "plain")
        for side in ("before", "after"):
            self.assertEqual(report[side]["corrected"], 1)
            self.assertEqual(report[side]["unique_corrected"], 1)
        self.assertEqual(compare([a], [a], "plain")["after"]["unique_corrected"], 0)

    def test_two_wrong_commits_can_trade_correct_characters(self):
        a, b = sample(), sample()
        b["states"][-4]["top"] = b["states"][-2]["top"] = b["states"][-1]["commit"] = "你号吗啊"
        report = compare([a], [b], "plain")
        for side in ("before", "after"):
            self.assertEqual(report[side]["correct"], 0)
            self.assertEqual(report[side]["unique_correct_chars"], 1)
        b["states"][-4]["top"] = b["states"][-2]["top"] = b["states"][-1]["commit"] = "你好吗"
        report = compare([a], [b], "plain")
        self.assertEqual(report["before"]["aligned_commits"], 0)
        self.assertEqual(report["after"]["unique_correct_chars"], 0)

    def test_long_rewrites_only_count_after_sixteen(self):
        a = sample()
        for n in (16, 17):
            a["parts"] = ["ni"] * n
            a["target"] = "你" * n
            raw = "".join(a["parts"])
            states = [dict(key=k, raw=raw[:i], top="你" * (i // 2), alts=[], commit="")
                      for i, k in enumerate(raw, 1)]
            states[-1]["top"] = "泥" + a["target"][1:]
            states.extend([{**states[-2], "key": "{bs}"}, {**states[-1]},
                           dict(key="{space}", raw="", top="", alts=[], commit=states[-1]["top"])])
            a.update(keys=[s["key"] for s in states], states=states)
            counts, _ = inspect(a, "plain")
            self.assertEqual((counts["lost"], counts["long_lost"]), (1, n - 16))


if __name__ == "__main__":
    unittest.main()
