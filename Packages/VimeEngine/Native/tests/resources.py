"""Portable host table discovery and versioning, without models or network access."""
from hashlib import sha256
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from host_resources import prepare, resources


class ResourceTests(unittest.TestCase):
    def test_optional_tables(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pack = root / "full.vdict"
            pack.write_bytes(b"word pack")
            prepare(root / "plain", resources(pack))
            self.assertEqual((root / "plain/VERSION").read_text().strip(), sha256(pack.read_bytes()).hexdigest())
            tables = root / "tables"
            tables.mkdir()
            (tables / "RimeData.bundle").mkdir()
            (tables / "unused.txt").write_text("unrelated")
            (tables / "KatakanaEnglish.tsv").write_text("T\\tgame\\tゲーム\\n")
            (tables / "radical_pinyin.dict.yaml").write_text("你\\tren'er\\n")
            (root / "vime_radical.dict.yaml").write_text("好\\tnv'zi\\n")
            sources = resources(pack, tables=tables)
            self.assertEqual(set(sources), {"native.vdict", "KatakanaEnglish.tsv", "vime_radical.dict.yaml"})
            self.assertEqual(sources["vime_radical.dict.yaml"], root / "vime_radical.dict.yaml")
            prepare(root / "first", sources)
            with self.assertRaises(ValueError):
                prepare(root / "first", sources)
            (root / "vime_radical.dict.yaml").unlink()
            prepare(root / "second", resources(pack, tables=tables))
            self.assertEqual((root / "second/vime_radical.dict.yaml").read_bytes(),
                             (tables / "radical_pinyin.dict.yaml").read_bytes())
            self.assertNotEqual((root / "first/VERSION").read_text(), (root / "second/VERSION").read_text())


if __name__ == "__main__":
    unittest.main()
