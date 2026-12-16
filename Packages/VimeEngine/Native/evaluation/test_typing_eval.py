import io
import unittest

from typing_eval import OPTIONS, Lines, Trial, capture, measure, rank, summarize, trials, variants


class TypingTests(unittest.TestCase):
    def test_disjoint_and_unique(self):
        dev = list(trials("dev"))
        holdout = list(trials("holdout"))
        self.assertTrue(dev and holdout)
        self.assertFalse({c.target for c in dev} & {c.target for c in holdout})
        self.assertEqual(len({c.name for c in dev + holdout}), len(dev + holdout))
        for case in dev + holdout:
            if case.group == "repair":
                self.assertEqual(case.actions, (*case.keys, ":back", case.keys[-1]))

    def test_control_has_no_synthetic_errors(self):
        controls = list(trials("control"))
        self.assertEqual({case.group for case in controls}, {"clean", "mixed", "initials", "repair"})
        self.assertEqual(len({c.name for c in controls}), len(controls))
        self.assertFalse({c.target for c in controls} &
                         {c.target for split in ("dev", "holdout") for c in trials(split)})

    def test_mutations(self):
        paths = set(variants("shi"))
        for pair in [("row", "sgi"), ("diagonal", "sbi"), ("drop", "si"),
                     ("repeat", "shhi"), ("swap", "hsi")]:
            self.assertIn(pair, paths)
        self.assertNotIn(("diagonal", "spi"), paths)

    def test_rank_and_prefix(self):
        case = Trial("a", "clean", "早饭", "zaofan", tuple("zaofan"))
        frames = [[], [("早", 2)], [("造", 3)], [], [], [("早饭", 3), ("早饭", 6)]]
        self.assertEqual(rank(frames[-1], case.target, 6), 2)
        self.assertEqual(measure(case, frames),
                         dict(rank=2, steps=6, opportunities=1, losses=1))
        with self.assertRaises(ValueError):
            measure(case, frames[:-1])

    def test_replay_checks_boundaries(self):
        case = Trial("a", "clean", "你", "ni", ("n", "i"))
        data = "@case 0\n"
        for action in [f":options={OPTIONS}", "n", "i"]:
            data += f"{action}\tcommit=\tpreedit=\n  caret=0\n  syllables=\n"
        data += "  [0] 你 / ni  keys=2 cost=3\n"
        self.assertEqual(capture([case], Lines(io.StringIO(data)))["a"]["rank"], 1)
        for broken in [data.replace("@case 0", "@case 1"), data.replace("commit=", "commit=你"),
                       data.replace("[0]", "[1]"), data + "@case 1\n"]:
            with self.assertRaises(ValueError):
                capture([case], Lines(io.StringIO(broken)))

    def test_paired_changes(self):
        cases = [Trial(k, "row", "你", k, tuple(k)) for k in ("mi", "nu")]
        before = {"mi": {"rank": 0}, "nu": {"rank": 1}}
        after = {k: dict(rank=r, steps=2, losses=0, opportunities=0) for k, r in zip(("mi", "nu"), (1, 6))}
        row = summarize(cases, after, before)["row"]
        self.assertEqual((row["top1"], row["gain1"], row["loss1"]), (1, 1, 1))
        self.assertEqual((row["top5"], row["gain5"], row["loss5"]), (1, 1, 1))
