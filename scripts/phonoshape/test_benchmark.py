"""Run from nova-macos: python3 -B scripts/phonoshape/test_benchmark.py."""

import tempfile
import unittest
from pathlib import Path

import benchmark
from corpus import read_corpus


class BenchmarkTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "data.tsv"

    def test_context_quote_is_literal(self):
        self.path.write_text('id\tcontext\n1\t"上文\n2\t右文"\n3\t\n')
        self.assertEqual([r["context"] for r in read_corpus(self.path)], ['"上文', '右文"', ""])

    def test_reject_bad_rows(self):
        for rows in ("1\n", "1\ta\tb\n", "1\ta\n1\tb\n"):
            self.path.write_text("id\tcontext\n" + rows)
            with self.assertRaises(ValueError):
                read_corpus(self.path)

    def test_tail_latency_keeps_outliers_and_strict_threshold(self):
        times = [1000] * 998 + [50000, 62000]
        self.path.write_text("1\t你好\t\t" + ",".join(map(str, times)) + ",\t\n")
        result = benchmark.metrics(self.path, {"1": "你好"})
        self.assertEqual(result["p999_ms"], 50)
        self.assertEqual(result["max_ms"], 62)
        self.assertEqual(result["over_50_ms"], 1)

    def test_proposal_loss_not_ranking_error(self):
        self.path.write_text(
            "1\tnini\t你你 泥你 \t1\t你\t泥你\t你你\n" "2\tnini\t你你 泥你 \t1\t你\t泥你\n"
        )
        self.assertEqual(
            benchmark.recall(self.path, {"1": "你你", "2": "你你"}),
            dict(proposed=2, missing_top=1, correct_proposal=2, in_candidates=1),
        )

    def test_space_separate_from_typing(self):
        self.path.write_text("private.1\t\t你\t700,800,51000,\t\n")
        result = benchmark.metrics(self.path, {"1": "你"}, {"1": 2})
        self.assertEqual(result["exact"], 1)
        self.assertEqual(result["keys"], 2)
        self.assertEqual(result["max_ms"], 0.8)
        self.assertEqual(result["space"]["max_ms"], 51)
        self.assertEqual(result["space"]["over_50_ms"], 1)

    def test_manual_slot_is_not_a_model_slot(self):
        line = "1\tni\t壬\t{}\t\t" + "\t".join("甲乙丙丁戊己庚辛壬")
        self.path.write_text(line.format(1))
        result = benchmark.recall(self.path, {"1": "壬"})
        self.assertEqual((result["missing_top"], result["in_candidates"]), (1, 1))
        self.path.write_text(line.format(9))
        with self.assertRaises(ValueError):
            benchmark.recall(self.path, {"1": "壬"})

    def test_reject_incomplete_commit_trace(self):
        for line in (
            "1\t\t你\t7,8,9,\t",
            "private.1\t你\t\t7,8,9,\t",
            "private.1\t\t你\t7,8,\t",
            "private.1\t\t你\t7,,9,\t",
            "private.1\t\t你\t7,8,-1,\t",
        ):
            self.path.write_text(line + "\n")
            with self.assertRaises(ValueError):
                benchmark.metrics(self.path, {"1": "你"}, {"1": 2})


if __name__ == "__main__":
    unittest.main()
