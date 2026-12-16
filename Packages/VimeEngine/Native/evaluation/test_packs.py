import sys
import unittest
from pathlib import Path
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from language_pack import (
    DIGITS, FINALS, FLOOR_WORD, time_phrases, double_pinyin, toneless, zhuyin, jamo,
    is_extended_cjk, downweight_digest, mandarin, japanese,
    load_glyph_ranges, glyphs_supported, load_zh_supplements, load_zh_downweights,
    load_ja_supplements, load_ja_orthography, load_ja_preferred,
    load_zh_collocations, load_zh_web_collocations, load_zh_bangumi,
    numbered_syllable, rank_scale, map_wanxiang_weight, zh_cost,
)
import zipfile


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
            ortho.write_text(
                '[{"reading":"あいすらんど","preferred":"アイスランド","alternatives":["愛斯蘭"],"weight":1.2},'
                '{"reading":"わるふざけ","preferred":"わるふざけ","alternatives":["悪ふざけ"],"authority":"atejiGuidance","weight":1.4}]',
                encoding="utf-8",
            )
            self.assertEqual(load_ja_orthography(ortho), {
                ("あいすらんど", "愛斯蘭"): 1800,
                ("わるふざけ", "悪ふざけ"): 2100,
            })
            self.assertEqual(load_ja_preferred(ortho), {
                ("あいすらんど", "アイスランド"): (240, ("愛斯蘭",)),
                ("わるふざけ", "わるふざけ"): (280, ("悪ふざけ",)),
            })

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
            self.assertFalse(is_extended_cjk("港"))
            self.assertTrue(is_extended_cjk("𢝳"))
            self.assertTrue(is_extended_cjk("㐀"))

    def test_mandarin_downweight_closure(self):
        self.assertTrue(is_extended_cjk("\u3400"))
        self.assertFalse(is_extended_cjk("\u4E00"))
        self.assertFalse(is_extended_cjk("\u9FFF"))
        self.assertTrue(is_extended_cjk("\uF900"))
        self.assertTrue(is_extended_cjk("\U00020000"))
        self.assertTrue(is_extended_cjk("\U000323AF"))

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            chars = [
                ("4F60", "nǐ"), ("597D", "hǎo"), ("4E16", "shì"), ("754C", "jiè"),
                ("5E73", "píng"), ("5B89", "ān"), ("4E1C", "dōng"), ("897F", "xī"),
            ]
            kt = "\n".join(f"U+{cp}: {py}" for cp, py in chars) + "\n"
            (root / "kTGHZ2013.txt").write_text(kt, encoding="utf-8")
            (root / "kMandarin_8105.txt").write_text(kt, encoding="utf-8")
            with zipfile.ZipFile(root / "Unihan.zip", "w") as zf:
                zf.writestr("Unihan_Readings.txt", "")
            (root / "pinyin.txt").write_text(
                "你好: ni hao\n世界: shi jie\n平安: ping an\n东西: dong xi\n", encoding="utf-8")
            (root / "cc_cedict.txt").write_text("", encoding="utf-8")
            (root / "essay-zh-hans.txt").write_text(
                "你\t10000\n好\t10000\n世\t10000\n界\t10000\n东\t10000\n西\t10000\n"
                "你好\t8000\n世界\t5000\n东西\t5000\n", encoding="utf-8")
            (root / "essay.txt").write_text("", encoding="utf-8")
            (root / "TSCharacters.txt").write_text("", encoding="utf-8")
            (root / "STCharacters.txt").write_text("", encoding="utf-8")
            (root / "tencent-ailab-embedding-zh-d200-v0.2.0-key.txt").write_bytes(b"")
            (root / "modern-chinese-common-words.txt").write_text("", encoding="utf-8")
            (root / "wanxiang_zi.dict.yaml").write_text("...\n", encoding="utf-8")
            (root / "wanxiang_diming.dict.yaml").write_text(
                "...\n你好\tni hao\t999999\n平安\tping an\t999999\n", encoding="utf-8")
            (root / "wanxiang_mingren.dict.yaml").write_text("...\n", encoding="utf-8")
            (root / "wanxiang_yiren.dict.yaml").write_text("...\n", encoding="utf-8")

            glyph_ranges = [(0x4E00, 0x9FFF)]
            results = {}
            for text, syllables, cost in mandarin(
                    lambda name: root / name,
                    supplements=[("你好", ("ni", "hao"), 9000), ("世界", ("shi", "jie"), 5000),
                                 ("东西", ("dong", "xi"), 5000)],
                    glyph_ranges=glyph_ranges,
                    collocations={("你", "好"): 500000.0},
                    web_collocations={("你", "好"): 500000.0},
                    bangumi=[("平安", 10000), ("好世", 10000)],
                    hard_downweight_hashes={downweight_digest("你好"), downweight_digest("平安")},
                    soft_downweight_factors={downweight_digest("世界"): 0.1}):
                results[text] = cost

            self.assertIn("你好", results)
            self.assertGreaterEqual(results["你好"], zh_cost(FLOOR_WORD))
            self.assertNotIn("平安", results)
            self.assertGreater(results["世界"], results["东西"])

    def test_jpinyin_proper_noun_and_person_suffix_penalties(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "TSCharacters.txt").write_text("經\t经\n濟\t济\n議\t议\n員\t员\n宮\t宫\n", encoding="utf-8")
            (root / "JPShinjitaiCharacters.txt").write_text("経\t經\n済\t濟\n", encoding="utf-8")
            (root / "pinyin.txt").write_text(
                "经济: jing ji\n京急: jing ji\n公私: gong si\n宫司: gong si\n"
                "议员: yi yuan\n役员: yi yuan\n", encoding="utf-8")
            (root / "kTGHZ2013.txt").write_text(
                "U+7ECF: jīng\nU+6D4E: jì\nU+4EAC: jīng\nU+6025: jí\n"
                "U+516C: gōng\nU+79C1: sī\nU+5BAB: gōng\nU+53F8: sī\n"
                "U+8BAE: yì\nU+5458: yuán\nU+5F79: yì\nU+5DE5: gōng\n", encoding="utf-8")
            (root / "kMandarin_8105.txt").write_text("", encoding="utf-8")
            (root / "cc_cedict.txt").write_text("", encoding="utf-8")
            with zipfile.ZipFile(root / "Unihan.zip", "w") as zf:
                zf.writestr("Unihan_Readings.txt", "")
            # Build minimal contiguous id.def covering up to 2041.
            id_lines = [f"{i} 名詞,一般,*,*,*,*,*" for i in range(2042)]
            (root / "id.def").write_text("\n".join(id_lines) + "\n", encoding="utf-8")
            (root / "connection_single_column.txt").write_text("2042\n", encoding="utf-8")
            for idx in range(10):
                (root / f"dictionary{idx:02}.txt").write_text("", encoding="utf-8")
            (root / "dictionary00.txt").write_text(
                "けいきゅう\t1929\t1929\t3382\t京急\n"
                "けいざい\t1851\t1851\t3608\t経済\n"
                "ぐうじ\t2040\t2040\t3840\t宮司\n"
                "ぐうじ\t1851\t1851\t5836\t宮司\n"
                "こうし\t1851\t1851\t5715\t公私\n"
                "ぎいん\t2040\t2040\t2275\t議員\n"
                "ぎいん\t1851\t1851\t4256\t議員\n"
                "やくいん\t1841\t1841\t4097\t役員\n",
                encoding="utf-8",
            )
            (root / "suffix.txt").write_text("", encoding="utf-8")
            jp = {}
            for row in japanese(lambda name: root / name, {}):
                if row[0] == "jpinyin":
                    _, _, text, weight, code = row
                    jp.setdefault((code, text), []).append(weight)
            self.assertLess(min(jp[("jingji", "経済")]), min(jp[("jingji", "京急")]))
            self.assertLess(min(jp[("gongsi", "公私")]), min(jp[("gongsi", "宮司")]))
            self.assertLess(min(jp[("yiyuan", "役員")]), min(jp[("yiyuan", "議員")]))
