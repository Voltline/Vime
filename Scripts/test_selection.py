"""Exercise test discovery with a disposable repository and no simulator."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class SelectionTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.results = self.root / "build/Results"
        self.results.mkdir(parents=True)
        (self.root / "Scripts").mkdir()
        for name in ("test.sh", "test_select.py"):
            shutil.copy(Path(__file__).with_name(name), self.root / "Scripts")
        self.git("init", "-q")
        self.git("config", "user.name", "Tests")
        self.git("config", "user.email", "tests@example.invalid")
        self.git("config", "commit.gpgSign", "false")
        self.source("Tests/UIKit/UI/Tea.swift", "final class TeaTests: XCTestCase {}")
        self.source("Tests/UIKit/App/Cup.swift", "final class CupTests: XCTestCase {}")
        self.source("Shared/UI/Tea.swift", "struct Tea {}")
        self.git("add", ".")
        self.git("commit", "-qm", "test: create fixture")

    def source(self, path, text):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.root, check=True)

    def listing(self, *args, base="HEAD", success=True):
        result = subprocess.run(["bash", "Scripts/test.sh", "--list", *args], cwd=self.root,
                                env=dict(os.environ, VIME_TEST_BASE=base, VIME_DERIVED_DATA=str(self.results.parent)),
                                capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        return result.stdout.split()

    def test_bad_base_is_not_an_empty_diff(self):
        self.listing(base="missing-branch", success=False)

    def test_unicode_untracked_file(self):
        self.source("Shared/UI/茶杯.swift", "struct Cup {}")
        self.assertEqual(self.listing(), ["TeaTests"])

    def test_rename_covers_both_modules(self):
        self.git("mv", "Shared/UI/Tea.swift", "Tests/UIKit/App/Tea.swift")
        self.assertIn("TeaTests", self.listing())

    def test_explicit_selection_stops_before_build_options(self):
        self.assertEqual(self.listing("TeaTests/testCup", "--", "FLAG=YES"), ["TeaTests/testCup"])

    def test_failed_selection(self):
        (self.results / "failed-VimeKeyboardTests.txt").write_text("VimeKeyboardTests/TeaTests/testCup\n")
        self.assertEqual(self.listing("--failed"), ["TeaTests/testCup"])

    def test_bad_timing_records_do_not_prevent_selection(self):
        for value in ([], {"TeaTests/testCup": None}, {"TeaTests/testCup": {"seconds": "slow"}}):
            with self.subTest(value=value):
                (self.results / "test-timings.json").write_text(json.dumps(value))
                self.assertEqual(self.listing("--module", "keyboard"), ["TeaTests"])

    def test_wrong_retry_bundle_is_rejected(self):
        (self.results / "failed-VimeKeyboardTests.txt").write_text("Other/TeaTests/testCup\n")
        self.listing("--failed", success=False)

    def test_results_keep_last_failures_when_no_tests_ran(self):
        path = self.results / "failed-VimeKeyboardTests.txt"
        def report(children):
            return subprocess.run(
                ["python3", "Scripts/test_select.py", "results", "VimeKeyboardTests", str(path)],
                cwd=self.root, capture_output=True, text=True,
                input=json.dumps({"testNodes": [{"nodeType": "Unit test bundle", "children": children}]}))
        case = {"nodeType": "Test Case", "nodeIdentifier": "TeaTests/testCup()", "result": "Failed"}
        self.assertNotEqual(report([case]).returncode, 0)
        self.assertEqual(path.read_text(), "VimeKeyboardTests/TeaTests/testCup\n")
        self.assertNotEqual(report([]).returncode, 0)
        self.assertEqual(self.listing("--failed"), ["TeaTests/testCup"])
        self.assertEqual(report([dict(case, result="Passed")]).returncode, 0)
        self.assertEqual(self.listing("--failed"), [])
