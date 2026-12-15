import sys
import unittest
from pathlib import Path
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from language_pack import (
    DIGITS, FINALS, time_phrases, double_pinyin, toneless, zhuyin, jamo,
    load_glyph_ranges, glyphs_supported, load_zh_supplements, load_zh_downweights,
    load_ja_supplements, load_ja_orthography,
    load_zh_collocations, load_zh_web_collocations, load_zh_bangumi,
    numbered_syllable, rank_scale, map_wanxiang_weight, zh_cost,
)


class ReadingTests(unittest.TestCase):
    def test_korean(self):
        self.assertEqual(jamo("한글"), "ㅎㅏㄴㄱㅡㄹ")
        self.assertEqual(jamo("닭과"), "ㄷㅏㄹㄱㄱㅗㅏ")

    def test_pinyin(self):
        self.assertEqual(toneless("lǚ"), "lv")
        self.assertEqual("nihao".translate(DIGITS), "64426")

    def test_zhuyin(self):
        for reading, expected in [("ni", "ㄋㄧ"), ("hao", "ㄏㄠ"), ("zhong", "ㄓㄨㄥ"),
                                  ("qing", "ㄑㄧㄥ"), ("yi", "ㄧ"), ("yue", "ㄩㄝ"),
                                  ("xiong", "ㄒㄩㄥ"), ("juan", "ㄐㄩㄢ"), ("shi", "ㄕ")]:
            self.assertEqual(zhuyin(reading), expected)

    def test_time_expressions_need_context_on_both_sides(self):
        words = {"今天": 60000, "下午": 21000, "中午": 6000, "今天去": 500, "今天有": 970,
                 "下午去": 175, "今天下午": 5000}
        inferred = time_phrases(words, {}, {})
        self.assertGreater(inferred["今天中午去"], 0)
        self.assertNotIn("今天中午有", inferred)
        self.assertNotIn("今天下午", inferred)
        self.assertNotIn("明天中午", inferred)

    def test_shuangpin(self):
        self.assertEqual(set(FINALS), {"flypy", "ziranma", "abc", "mspy", "sogou", "pyjj"})
        for scheme, code in [("flypy", "hc"), ("ziranma", "hk"), ("mspy", "hk"),
                             ("sogou", "hk"), ("abc", "hk"), ("pyjj", "hd")]:
            self.assertEqual(double_pinyin("hao", scheme), code)
        self.assertEqual(double_pinyin("qing", "mspy"), "q;")
        self.assertEqual(double_pinyin("zhong", "abc"), "as")

    def test_curated_lexicon_loaders(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            glyphs = root / "glyphs.txt"
            glyphs.write_text("# comment\n4E00-9FFF\n2000B-2000B\n", encoding="utf-8")
            ranges = load_glyph_ranges(glyphs)
            self.assertTrue(glyphs_supported("你好", ranges))
            self.assertTrue(glyphs_supported("\U0002000B", ranges))
            self.assertFalse(glyphs_supported("\U0002000C", ranges))

            zh_sup = root / "zh.txt"
            zh_sup.write_text("# header\n一键三连\tyi jian san lian\n新词\txin ci\t9000\n", encoding="utf-8")
            self.assertEqual(load_zh_supplements([zh_sup]), [
                ("一键三连", ("yi", "jian", "san", "lian"), 5000),
                ("新词", ("xin", "ci"), 9000),
            ])

            dw = root / "dw.txt"
            dw.write_text("# header\n垃圾词\tspam\n", encoding="utf-8")
            self.assertEqual(load_zh_downweights([dw]), {"垃圾词"})

            ja_tsv = root / "ja.txt"
            ja_tsv.write_text("# header\nパープレキシティ\tぱーぷれきしてぃ\n", encoding="utf-8")
            ja_json = root / "ja.json"
            ja_json.write_text('[{"reading":"きどくむし","surface":"既読無視","value":-18.0}]', encoding="utf-8")
            self.assertEqual(load_ja_supplements([ja_tsv, ja_json]), [
                ("ぱーぷれきしてぃ", "パープレキシティ", 4500),
                ("きどくむし", "既読無視", 6600),
            ])

            ortho = root / "ortho.json"
            ortho.write_text('[{"reading":"あいすらんど","preferred":"アイスランド","alternatives":["愛斯蘭"],"weight":1.2}]', encoding="utf-8")
            self.assertEqual(load_ja_orthography(ortho), {("あいすらんど", "愛斯蘭"): 1800})

            col = root / "col.txt"
            col.write_text("# words: 1000\n我 的\t10\n", encoding="utf-8")
            self.assertAlmostEqual(load_zh_collocations([col])[("我", "的")], 300000.0)

            web_col = root / "web_col.txt"
            web_col.write_text("# comment\n的 同时\t250.5\n", encoding="utf-8")
            self.assertAlmostEqual(load_zh_web_collocations([web_col])[("的", "同时")], 250.5)

            bgm = root / "bgm.txt"
            bgm.write_text("# comment\n原神\t1000\n", encoding="utf-8")
            self.assertEqual(load_zh_bangumi([bgm]), [("原神", 1000)])

            self.assertEqual(numbered_syllable("lv4"), "lv")
            self.assertEqual(numbered_syllable("nue4"), "nve")
            self.assertEqual(numbered_syllable("Zhong1"), "zhong")
            scaled = rank_scale(["a", "b", "c"], {"x": 100.0, "y": 50.0})
            self.assertEqual(scaled["a"], 100.0)
            self.assertEqual(scaled["b"], 50.0)
            self.assertAlmostEqual(scaled["c"], 50.0 * 2 / 3)
            self.assertAlmostEqual(map_wanxiang_weight(1, 100, 0.35, 3.0), 0.35)
            self.assertAlmostEqual(map_wanxiang_weight(100, 100, 0.35, 3.0), 3.0)
            self.assertLess(zh_cost(180.0), 18421)
            self.assertGreater(zh_cost(0.3), 18421)
