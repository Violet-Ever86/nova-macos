import unittest

from soak import metrics


class SoakTest(unittest.TestCase):
    def setUp(self):
        self.log = [
            "key\t1\t1\t1000\t500\t\n",
            "key\t1\t2\t6000\t3000\t0.3,1,0.4\n",
            "footprint\t1\t300\n",
            "key\t2\t1\t2000\t800\t\n",
            "footprint\t2\t100\n",
            "ps_tree_retries=4\n",
        ]

    def test_metrics(self):
        report = metrics(self.log, 1, 3)
        self.assertEqual(report["reviews"], 1)
        self.assertEqual(report["retries"], 4)
        self.assertEqual(report["wall"]["p95_ms"], 6)
        self.assertEqual(report["cpu"]["p95_ms"], 3)
        self.assertEqual(report["footprint_bytes"]["peak"], 300)

    def test_missing_or_duplicated_keys(self):
        for lines in (self.log[:-1], self.log[1:], self.log[:1] + self.log, self.log[:3] + self.log[4:]):
            with self.assertRaises(ValueError):
                metrics(lines, 1, 3)


if __name__ == "__main__":
    unittest.main()
