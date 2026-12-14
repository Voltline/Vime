import json
import unittest
from quality import HERE, compact, corpus, selection_cases, summarize, verify_selections


class QualityTests(unittest.TestCase):
    def test_frozen_corpus(self):
        cases = corpus()
        reference = json.loads((HERE / "quality-reference.json").read_text())
        report = summarize(cases, reference, reference)
        self.assertEqual((len(cases), len(report["groups"])), (150, 20))
        self.assertFalse(report["regressed_groups"])
        self.assertFalse(report["rank_drops"])
        self.assertTrue(all(len(row) <= 5 for row in reference.values()))
        self.assertEqual(reference["wubi-jhnh"], ["早"])
        self.assertEqual(reference["wubi-wqiyvbganvlwjj"][0], "你好世界")
        self.assertEqual(reference["quick-lykptwl"], [])

    def test_pick_must_commit_once_and_consume_the_input(self):
        cases = [dict(id=name, layout="fullPinyin", group="short", actions=["n", "i"], accept=["你"])
                 for name in ("hit", "missing")]
        targets = selection_cases(cases, {"hit": ["呢", "你"], "missing": ["尼"]})
        self.assertEqual([t["actions"] for t in targets], [["n", "i", ":pick=1"]])
        head = "n\tcommit=\tpreedit=n\ni\tcommit=\tpreedit=ni\n:pick=1\tcommit=你\tpreedit="
        report = verify_selections(cases, targets, {"hit": head + "\n"})
        self.assertEqual(report["groups"]["fullPinyin/short"],
                         dict(cases=2, direct=1, missing=1, failed=0))
        for trace in (head + "i\n", head.replace("commit=你", "commit=尼"),
                      head + "\n  [0] 你 / ni  keys=2 cost=0\n",
                      head.replace("i\tcommit=", "i\tcommit=你")):
            self.assertIn("hit", verify_selections(cases, targets, {"hit": trace})["failures"])

    def test_one_layout_cannot_mask_another(self):
        a, b = (dict(id=k, layout=k, group="short", actions=["i"], accept=["輸", "输"]) for k in ("a", "b"))
        old = {"a": ["輸"], "b": ["书"]}
        new = {"a": ["书"], "b": ["输"]}
        result = summarize([a, b], old, new)
        self.assertEqual(result["regressed_groups"], ["a/short"])
        self.assertEqual(result["rank_drops"], {"a": {"before": 1, "after": 0}})
        with self.assertRaises(ValueError):
            summarize([a, b], old, {"b": ["输"]})
        with self.assertRaises(ValueError):
            compact([a], {"a": []})
