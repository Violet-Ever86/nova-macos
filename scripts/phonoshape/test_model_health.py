import unittest

from model_health import compare, draw
from quick import PAIRS


class ModelHealthTest(unittest.TestCase):
    def test_samples_rotate_combinations_without_overlap(self):
        rows = [dict(id=str(10000+i), domain=str(i//9), split="eval1", sentence="字"*(4+i%9))
                for i in range(12*9)]
        sampled = list(draw(rows, [42, 43], {"10000"}))
        self.assertEqual(len({r["id"] for r,_,_ in sampled}),24)
        self.assertNotIn("10000", {r["id"] for r,_,_ in sampled})
        for seed in (42, 43):
            self.assertEqual({p for _,p,s in sampled if s==seed},set(PAIRS))
        rows.append(dict(rows[0],id="holdout",split="eval3"))
        self.assertEqual(sampled, list(draw(rows,[42,43],{"10000"})))

    def test_recall_is_not_top_one_and_tree_change_is_not_invisible(self):
        r = dict(id="1",seed=1,mode="plain",sp="zrm",aux="zrm",raw="nihk",
                 target="你好",text="泥好",alts=[])
        diff = compare([r],[dict(r,alts=["你好"])])["plain"]
        self.assertEqual((diff["added"],diff["wins"]),(1,0))
        stock = dict(r,mode="stock",fingerprint="a")
        self.assertEqual(compare([stock],[dict(stock,fingerprint="b")])["stock"]["fingerprint"],1)
        with self.assertRaisesRegex(ValueError,"unpaired"):
            compare([r],[dict(r,raw="nirehk")])
        with self.assertRaises(ValueError):
            compare([r],[])
