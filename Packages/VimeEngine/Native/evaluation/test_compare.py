import unittest
from compare import first_difference, report


class ComparisonTests(unittest.TestCase):
    def test_first_different_frame_and_missing_coverage(self):
        start = dict(action="n", preedit="n", candidates=[], edits=[], syllables=[])
        end = dict(start, action="i", preedit="ni", candidates=["你", "尼"])
        case = dict(id="ni", layout="fullPinyin", actions=["n", "i"], accept=["你"])
        reference = {"ni": [start, end]}
        changed = [start, dict(end, candidates=["尼", "你"])]
        result = report([case], reference, {"ni": changed})
        self.assertEqual(result["first_differences"]["ni"]["step"], 2)
        self.assertEqual(result["groups"]["fullPinyin"]["mrr5"], .5)
        self.assertEqual(report([case], reference, {})["groups"]["fullPinyin"]["missing"], 1)
        self.assertEqual(first_difference([start], [dict(start, edits=["错"])])["field"], "edits")

    def test_identical_final_text_does_not_hide_duplicate_commit(self):
        insert = dict(action="x", preedit="", candidates=[], edits=["你"], syllables=[])
        case = dict(id="commit", layout="fullPinyin", actions=["x", "x"], document="你")
        expected = {"commit": [insert, dict(insert, edits=[])]}
        result = report([case], expected, {"commit": [insert, insert]})
        self.assertEqual(result["groups"]["edits/preedit"]["top1"], 0)
        self.assertEqual(result["first_differences"]["commit"]["step"], 2)
