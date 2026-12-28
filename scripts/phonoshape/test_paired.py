"""Run from nova-macos: python3 -B scripts/phonoshape/test_paired.py."""

import unittest

from paired import compare, stable_rewrites


def sample(uid, aux, result="你好", first="你"):
    return dict(id=uid, sp="zrm", aux=aux, raw="nihk", target="你好", result=result,
                ends=[first, result])


class PairedTest(unittest.TestCase):
    def test_net_zero_still_reports_loss_and_gain(self):
        stock = [sample("1", "-"), sample("2", "-", "泥好"), sample("3", "-")]
        plain = [sample("1", "moqi", "泥好"), sample("2", "zrm"), sample("3", "flypy", first="泥")]
        report = compare(stock, plain)
        self.assertEqual(report["total"], dict(cases=3, stock=2, plain=2, both=1,
                                               different_prefix=1, gain=1, loss=1))
        self.assertEqual([(r["id"], r["kind"]) for r in report["changes"]],
                         [("1", "loss"), ("2", "gain")])

    def test_stable_rewrites_require_three_aligned_endpoints(self):
        rows = [
            dict(target="卡摩牌电", ends=["卡", "卡莫", "卡莫牌", "喀摩牌电"]),
            dict(target="中医调养", ends=["种", "种一", "种一条", "中医调养"]),
            dict(target="中医调养", ends=["种", "种", "种一条", "中医调养"]),
            dict(target="中医调养", ends=["中", "种一", "种一条", "中医调养"]),
        ]
        self.assertEqual(stable_rewrites(rows), dict(lost=1, corrected=1, other=0))

    def test_rejects_unpaired_data(self):
        a, b = sample("1", "-"), sample("1", "zrm")
        for x, y in [([], []), ([a], []), ([a, a], [b, b]), ([a], [a])]:
            with self.assertRaises(ValueError):
                compare(x, y)
        for change in [dict(id="2"), dict(sp="flypy"), dict(raw="nihj"),
                       dict(target="泥好"), dict(result="泥好"), dict(ends=["你好"])]:
            with self.assertRaises(ValueError):
                compare([a], [{**b, **change}])


if __name__ == "__main__":
    unittest.main()
