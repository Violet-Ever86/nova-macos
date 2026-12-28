import unittest

from cost import parse


class CostTest(unittest.TestCase):
    output = "7\t你\t\t400,1200,\t\n"
    log = ("key\t7\t1\t400\t200\t\nkey\t7\t2\t1200\t1600\t\n"
           "ps_rank_batches=1/2\nps_parents=8/20\n")

    def test_preserve_outliers_and_multiple_threads(self):
        wall, cpu, tops, counters = parse(self.output, self.log, [("7", 2)])
        self.assertEqual((wall, cpu, tops), ([400, 1200], [200, 1600], ["你"]))
        self.assertEqual(counters["ps_parents"], [8, 20])

    def test_reject_missing_wrong_or_extra_key(self):
        for log in (self.log.split("\n")[0], self.log.replace("1200", "1199"),
                    self.log.replace("7\t2", "7\t1"), self.log+self.log,
                    self.log.replace("8/20", "21/20")):
            with self.assertRaises(ValueError):
                parse(self.output, log, [("7", 2)])

    def test_reject_early_commit(self):
        with self.assertRaises(ValueError):
            parse(self.output.replace("你\t\t", "你\t你\t"), self.log, [("7", 2)])
