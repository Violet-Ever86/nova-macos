"""Paired stability counters must not hide disappearing correct endpoints."""

import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "long_mixed", Path(__file__).with_name("long-mixed.py")
)
trial = importlib.util.module_from_spec(spec)
spec.loader.exec_module(trial)


class LongMixedTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.a = Path(temp.name) / "a"
        self.b = self.a.with_name("b")
        self.a.mkdir()
        self.b.mkdir()
        self.base = dict(
            id="1",
            target="甲乙丙丁",
            sp="zrm",
            aux="moqi",
            mode="random",
            raw="abcdefgh",
            keys=9,
            correct=True,
            faults=[],
            endpoints=[True] * 4,
            dropped=[0, 1, 1, 0],
        )
        assignments = patch.object(
            trial,
            "assignments",
            return_value=[("zrm", "moqi", dict(self.base, sentence=self.base["target"]))],
        )
        assignments.start()
        self.addCleanup(assignments.stop)
        self.write(self.a)

    def write(self, folder, **changes):
        (folder / "cases.jsonl").write_text(json.dumps(dict(self.base, **changes)) + "\n")

    def test_shared_endpoints(self):
        self.write(self.b, endpoints=[True, False, True, True], dropped=[0, 2, 1, 1])
        result = trial.compare(self.a, self.b)
        self.assertEqual(result["common"], 1)
        self.assertEqual(result["before"]["jumps"], 0)
        self.assertEqual(result["after"]["jumps"], 1)
        self.assertEqual(result["after"]["endpoints"], 3)
        self.assertEqual(result["after"]["lost_keys"], 4)

    def test_unpaired_or_invalid(self):
        for change in (
            dict(raw="abcd"),
            dict(faults=["space"]),
            dict(endpoints=[True]),
            dict(id="2"),
        ):
            with self.subTest(**change):
                self.write(self.b, **change)
                with self.assertRaises(ValueError):
                    trial.compare(self.a, self.b)
        (self.b / "cases.jsonl").write_text("")
        with self.assertRaises(ValueError):
            trial.compare(self.a, self.b)


if __name__ == "__main__":
    unittest.main()
