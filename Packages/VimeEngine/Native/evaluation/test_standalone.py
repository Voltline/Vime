import unittest
from unittest.mock import Mock, patch

from standalone import checked, exported


class StandaloneTests(unittest.TestCase):
    def test_legacy_evidence(self):
        for value in ("-lrime_api -lrime", "libRime.a", "VimeRime/Sources/Bridge.cpp",
                      "AzooKeyKanaKanjiConverter", "RimeData.bundle", "vime_pinyin.table.bin",
                      "rime_process_key"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                checked("link", value)
        self.assertEqual(checked("pack", "rime/rime-essay-simp"), "rime/rime-essay-simp")

    @patch("standalone.subprocess.check_output")
    def test_c_symbols(self, nm):
        header = Mock()
        header.read_text.return_value = "/* vime_type() */ unsigned vime_caret(void);"
        nm.return_value = "123 T _vime_caret\n"
        self.assertEqual(exported(header, "lib.a"), 1)
        for symbols in ("", "123 T vime_type\n", "123 T vime_caret\n999 T vime_hidden\n"):
            nm.return_value = symbols
            with self.assertRaises(ValueError):
                exported(header, "lib.a")
