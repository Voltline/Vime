"""Check the release pins without invoking Xcode or writing into a checkout."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import engine_pin as pin


class EnginePinTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        root = Path(workspace.name)
        paths = {}
        for name in ("LOCK", "PIN", "PBX"):
            src = getattr(pin, name)
            paths[name] = root / src.name
            paths[name].write_bytes(src.read_bytes())
        overrides = patch.multiple(pin, **paths)
        overrides.start()
        self.addCleanup(overrides.stop)

    def test_failed_resolution_restores_three_files(self):
        before = {p: p.read_bytes() for p in (pin.LOCK, pin.PBX, pin.PIN)}

        def fail(*args, **kwargs):
            pin.LOCK.write_text("partial lock")
            raise subprocess.CalledProcessError(1, "xcodebuild")

        with patch.object(sys, "argv", ["engine_pin.py", "--update", "a" * 40]), \
                patch.object(subprocess, "run", fail), self.assertRaises(subprocess.CalledProcessError):
            pin.main()
        for path, original in before.items():
            self.assertEqual(path.read_bytes(), original)

    def test_resolver_must_update_lock(self):
        old = pin.PIN.read_text()
        with patch.object(sys, "argv", ["engine_pin.py", "--update", "b" * 40]), \
                patch.object(subprocess, "run"), patch("sys.stderr"), self.assertRaises(SystemExit):
            pin.main()
        self.assertEqual(pin.PIN.read_text(), old)
        self.assertIn(old.strip(), pin.PBX.read_text())
        self.assertIn(old.strip(), pin.LOCK.read_text())
