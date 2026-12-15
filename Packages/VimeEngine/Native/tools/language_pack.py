"""Compile source text into Vime language packs. Only --fetch accesses GitHub or PyPI."""
import argparse
from collections import Counter
from functools import lru_cache
import hashlib
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unicodedata

DATA = Path(__file__).resolve().parents[1] / "data"
SOURCES = json.loads((DATA / "sources.json").read_text())
FINALS = json.loads((DATA / "shuangpin.json").read_text())
FINALS["sogou"] = FINALS["mspy"]
DIGITS = str.maketrans("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999")
ZH = ("zh", "nineKey", "shuangpin", "bopomofo")
LAYOUTS = ZH + ("cangjie", "quick", "wubi", "jyutping")


def checked(cache, name, fetch):
    spec = SOURCES[name]
    dest = cache / name
    if not dest.is_file() and fetch and "package" in spec:
        cache.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=cache) as scratch:
            subprocess.run([sys.executable, "-m", "pip", "download", "--only-binary=:all:",
                            "--no-deps", "--dest", scratch,
                            spec["package"] + "==" + spec["version"]], check=True)
            wheel = Path(scratch) / name
            if hashlib.sha256(wheel.read_bytes()).hexdigest() != spec["sha256"]:
                raise ValueError(f"Unexpected wheel: {name}")
            wheel.replace(dest)
    if not dest.is_file() and fetch:
        cache.mkdir(parents=True, exist_ok=True)
        endpoint = "repos/{repo}/contents/".format(**spec) + spec.get("path", name) + "?ref=" + spec["ref"]
        with tempfile.NamedTemporaryFile(dir=cache) as f:
            subprocess.run(["gh", "api", "-H", "Accept: application/vnd.github.raw+json", endpoint],
                           stdout=f, check=True)
            f.seek(0)
            content = f.read()
        if hashlib.sha256(content).hexdigest() != spec["sha256"]:
            raise ValueError(f"Unexpected download: {name}")
        dest.write_bytes(content)
    if hashlib.sha256(dest.read_bytes()).hexdigest() != spec["sha256"]:
        raise ValueError(f"Checksum mismatch: {name}")
    return dest


def toneless(syllable):
    nfd = unicodedata.normalize("NFD", syllable.lower()).replace("u\u0308", "v")
    return "".join(c for c in nfd if "a" <= c <= "z")


def double_pinyin_alternate(syllable, scheme):
    if scheme == "pyjj" and syllable[0] in "ae":
        return syllable[0] + (syllable if len(syllable) == 1 else FINALS[scheme][syllable])
    if syllable in ("ju", "qu", "xu", "yu"):
        return syllable[0] + FINALS[scheme]["v"]
    if scheme == "mspy" and syllable in ("lve", "nve"):
        return syllable[0] + "v"
    return ""


_JYUT_RULES = (
    (re.compile(r"^jy?([aeiou])"), r"y\1"),
    (re.compile(r"^jyu"), "ju"),
    (re.compile(r"yu(?!ng|k)"), "y"),
    (re.compile(r"(g|k)u(?!ng|k)"), r"\1wu"),
    (re.compile(r"eoi(?=\d)"), "eoy"),
    (re.compile(r"eo"), "oe"),
    (re.compile(r"oe"), "eo"),
    (re.compile(r"aa(?=\d)"), "a"),
)


@lru_cache(None)
def jyutping_forms(part):
    forms = [part]
    seen = {part}
    for pat, repl in _JYUT_RULES:
        for cur in list(forms):
            nxt = pat.sub(repl, cur)
            if nxt != cur and nxt not in seen:
                seen.add(nxt)
                forms.append(nxt)
    out = []
    out_seen = set()
    for form in forms:
        plain = re.sub("[1-6]", "", form)
        if plain and plain not in out_seen:
            out_seen.add(plain)
            out.append(plain)
    return tuple(out)


@lru_cache(None)
def double_pinyin(syllable, scheme):
    finals = FINALS[scheme]
    if syllable[0] in "aeo":
        if scheme in ("flypy", "ziranma"):
            if len(syllable) < 3:
                return syllable if len(syllable) == 2 else syllable * 2
            terminal = finals.get(syllable[1:], finals.get(syllable))
            return syllable[0] + terminal if terminal else ""
        terminal = syllable if len(syllable) == 1 else finals.get(syllable)
        return "o" + terminal if terminal else ""
    initials = dict(zip(("zh", "ch", "sh"), {"abc": "aev", "pyjj": "vui"}.get(scheme, "viu")))
    head = syllable[:2] if syllable[:2] in initials else syllable[:1]
    tail = syllable[len(head):]
    terminal = finals.get(tail, tail if len(tail) == 1 else "")
    return initials.get(head, head) + terminal if terminal else ""


@lru_cache(None)
def zhuyin(s):
    # 大千键位对应的符号，声调由输入端作为音节结束符处理。
    initials = dict(zip("bpmfdtnlgkhjqxrzcs", "ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄐㄑㄒㄖㄗㄘㄙ"))
    initials.update(zh="ㄓ", ch="ㄔ", sh="ㄕ")
    initial = next((x for x in (s[:2], s[:1]) if x in initials), "")
    onset = initials.get(initial, "")
    final = s[len(initial):]
    if s in ("zhi", "chi", "shi", "ri", "zi", "ci", "si"):
        return onset
    if s.startswith("y"):
        tail = s[1:]
        final = ("v" + tail[1:] if tail.startswith("u") else
                 tail if tail.startswith("i") else "i" + tail)
    if s.startswith("w"):
        final = s[1:] if s.startswith("wu") else "u" + s[1:]
    if initial in ("j", "q", "x") and final.startswith("u"):
        final = "v" + final[1:]
    final = {"iu": "iou", "ui": "uei", "un": "uen", "in": "ien", "ing": "ieng",
             "vn": "ven", "ong": "ueng", "iong": "veng", "ue": "ve"}.get(final, final)
    medial = ""
    if final.startswith(("i", "u", "v")):
        medial = {"i": "ㄧ", "u": "ㄨ", "v": "ㄩ"}[final[0]]
        final = final[1:]
    if medial and final == "e":
        final = "eh"
    endings = dict(zip(("a","o","e","eh","ai","ei","ao","ou","an","en","ang","eng","er"),
                       "ㄚㄛㄜㄝㄞㄟㄠㄡㄢㄣㄤㄥㄦ"))
    return onset + medial + endings.get(final, "") if final in endings or not final else ""


def cost(frequency):
    return max(1, round(1000 * math.log(100_000_000 / max(1, frequency))))


def counts(path):
    with path.open(encoding="utf-8") as f:
        return {word: int(n) for word, n, *_ in (line.split() for line in f if line.strip())
                if n.isdigit()}


def time_phrases(freq, traditional, simplify):
    # Interpolate date + time-of-day combinations using two corpora. Project
    # a continuation onto a more precise time only if both kinds of time
    # expressions have actually been seen with that continuation.
    days = ("今天", "明天", "后天", "昨天", "前天") + tuple(
        stem + day for stem in ("星期", "周") for day in "一二三四五六日")
    periods = ("早上", "上午", "中午", "下午", "傍晚", "晚上", "凌晨")
    observed = Counter()
    heads = days + periods
    for source, conversion in ((freq, None), (traditional, simplify)):
        for word, n in source.items():
            if n and 2 <= len(word) <= 5:
                if conversion is not None:
                    word = word.translate(conversion)
                if word.startswith(heads):
                    observed[word] += n
    total = sum(observed[p] for p in periods)
    if not total:
        return {}
    generated = {}
    for day in days:
        if not observed[day]:
            continue
        tails = [w[len(day):] for w in observed if w.startswith(day) and len(w) > len(day)
                 and any(observed[p + w[len(day):]] for p in periods)]
        for part in periods:
            if not observed[part]:
                continue
            # Limit inferred frequency to a small fraction of the observed
            # day expression. Preserve explicit counts when higher.
            fraction = observed[part] / total
            label = day + part
            generated[label] = max(observed[label], round(observed[day] * fraction / 128))
            for tail in tails:
                generated[label + tail] = round(observed[day + tail] * fraction / 16)
    return {text: n for text, n in generated.items() if n > freq.get(text, 0)}


def load_glyph_ranges(path):
    if not path:
        return None
    ranges = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "-" not in line:
            continue
        lo, hi = line.split("-", 1)
        ranges.append((int(lo, 16), int(hi, 16)))
    ranges.sort()
    return ranges


def glyphs_supported(text, ranges):
    if ranges is None:
        return True
    import bisect
    starts = [r[0] for r in ranges]
    for ch in text:
        cp = ord(ch)
        if cp < 0x3400:
            continue
        i = bisect.bisect_right(starts, cp) - 1
        if i < 0 or cp > ranges[i][1]:
            return False
    return True


def load_zh_supplements(paths):
    entries = []
    for path in paths or ():
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "\t" not in line:
                continue
            parts = line.split("\t")
            word = parts[0].strip()
            syllables = tuple(toneless(s) for s in parts[1].split() if toneless(s))
            if not word or len(syllables) != len(word):
                continue
            freq = int(parts[2]) if len(parts) >= 3 and parts[2].strip().isdigit() else 5000
            entries.append((word, syllables, freq))
    return entries


DOWNWEIGHT_SALT = "vime-rime-downweight:"


def load_zh_downweight_hashes(hard_paths, soft_paths):
    """Salted word hashes, as the app's Rime build commits them, to the cost
    each adds: a hard one 6000, a soft one the log of its frequency factor."""
    penalties = {}
    for path in soft_paths or ():
        for line in path.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#"):
                digest, factor = line.split("\t")
                penalties[digest] = round(1000 * math.log(1 / float(factor)))
    for path in hard_paths or ():
        for line in path.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#"):
                penalties[line.strip()] = 6000
    return penalties


def downweight_penalty(word, words, hashes):
    if word in words:
        return 6000
    if not hashes:
        return 0
    digest = hashlib.sha256((DOWNWEIGHT_SALT + word).encode("utf-8")).hexdigest()[:16]
    return hashes.get(digest, 0)


def load_zh_downweights(paths):
    words = set()
    for path in paths or ():
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            words.add(line.split("\t", 1)[0].strip())
    return words


def load_ja_supplements(paths):
    entries = []
    for path in paths or ():
        raw = path.read_text(encoding="utf-8")
        if path.suffix == ".json":
            for item in json.loads(raw):
                reading = item.get("reading", "").strip()
                surface = item.get("surface", "").strip()
                if not reading or not surface:
                    continue
                val = float(item.get("value", -12.0))
                # Map log-prob style value (-12..-18) to Mozc-like positive cost (4500..6500).
                weight = max(1500, min(9000, round(4500 + max(0.0, (-val - 12.0)) * 350)))
                entries.append((reading, surface, weight))
        else:
            for line in raw.splitlines():
                line = line.strip()
                if not line or line.startswith("#") or "\t" not in line:
                    continue
                surface, reading = line.split("\t", 1)
                surface, reading = surface.strip(), reading.strip()
                if surface and reading:
                    entries.append((reading, surface, 4500))
    return entries


def load_ja_orthography(path):
    penalties = {}
    if not path:
        return penalties
    for item in json.loads(path.read_text(encoding="utf-8")):
        reading = item.get("reading", "")
        weight = float(item.get("weight", 1.0))
        penalty = max(500, round(weight * 1500))
        for alt in item.get("alternatives", ()):
            key = (reading, alt)
            penalties[key] = max(penalties.get(key, 0), penalty)
    return penalties


def mandarin(source, supplements=(), downweights=None, glyph_ranges=None, downweight_hashes=None):
    frequencies = counts(source("essay-zh-hans.txt"))
    frequencies.update(time_phrases(frequencies, counts(source("essay.txt")), translations(source("TSCharacters.txt"))))
    downweights = downweights or set()
    readings = {}
    variants = {}
    for name in ("kMandarin_8105.txt", "kTGHZ2013.txt"):
        for line in source(name).read_text().splitlines():
            m = re.match(r"U\+([0-9A-F]+):\s+([^\s#]+)", line)
            if not m:
                continue
            char = chr(int(m[1], 16))
            if not glyphs_supported(char, glyph_ranges):
                continue
            spellings = [toneless(item) for item in m[2].split(",")]
            if not all(spellings):
                continue
            readings.setdefault(char, spellings[0])
            variants.setdefault(char, set()).update(spellings)
    for char, pinyin in readings.items():
        for variant in sorted(variants[char]):
            yield char, (variant,), cost(frequencies.get(char, 1)) + (0 if variant == pinyin else 4500)
    phrases = {}
    for line in source("pinyin.txt").read_text().splitlines():
        if line.startswith("#") or ": " not in line:
            continue
        word, value = line.split(": ", 1)
        syllables = tuple(map(toneless, value.split()))
        if len(syllables) == len(word) and all(syllables):
            phrases.setdefault(word, syllables)
    emitted = set()
    for word, n in frequencies.items():
        if not 2 <= len(word) <= 8 or not glyphs_supported(word, glyph_ranges):
            continue
        syllables = phrases.get(word) or tuple(readings.get(c) for c in word)
        if all(syllables):
            penalty = downweight_penalty(word, downweights, downweight_hashes)
            emitted.add((word, syllables))
            yield word, syllables, cost(n) + penalty
    for word, syllables, freq in supplements:
        if not 2 <= len(word) <= 12 or not glyphs_supported(word, glyph_ranges):
            continue
        if (word, syllables) in emitted:
            continue
        penalty = downweight_penalty(word, downweights, downweight_hashes)
        yield word, syllables, cost(max(freq, frequencies.get(word, 0))) + penalty


def table(path):
    body = path.read_text(encoding="utf-8").partition("\n...\n")[2]
    for line in body.splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 2 and parts[0].strip() == parts[0] and parts[0]:
            yield parts[0], parts[1], parts[2] if len(parts) >= 3 else ""


def translations(path):
    mapping = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or "\t" not in line:
            continue
        char, values = line.split("\t", 1)
        if len(char) == 1:
            mapping[char] = values.split()[0]
    return str.maketrans(mapping)


def emoji_words(source, readings, chinese):
    import xml.etree.ElementTree as ET
    catalog = json.loads(source("EmojiCatalog.json").read_text())
    spelling = {}
    for group in catalog["groups"]:
        for item in group["items"]:
            symbol = item["text"]
            if any(0x1f3fb <= ord(c) <= 0x1f3ff for c in symbol):
                continue
            spelling[symbol.replace("\ufe0f", "")] = symbol
            words = re.findall("[a-z]+", item["name"].lower())
            for i, key in enumerate(words):
                yield "emoji", key, symbol, i + len(words), ""
            if len(words) > 1:
                yield "emoji", "".join(words), symbol, 0, ""
    if chinese:
        for name in ("ChineseEmojiHans.tsv", "ChineseEmojiHant.tsv", "ChineseEmojiPinyin.tsv"):
            for line in source(name).read_text(encoding="utf-8").splitlines():
                if line.startswith("#") or "\t" not in line:
                    continue
                key, symbols = line.split("\t", 1)
                for i, symbol in enumerate(symbols.split()):
                    if symbol.replace("\ufe0f", "") in spelling:
                        yield "emoji", "".join(key.lower().split()), symbol, i, ""
    if readings is None:
        return
    for name in ("annotations", "annotationsDerived"):
        for element in ET.parse(source("ja-" + name + ".xml")).iter("annotation"):
            symbol = spelling.get(element.attrib["cp"])
            if not symbol or not element.text or element.text in ("↑↑↑", "∅∅∅"):
                continue
            for keyword in element.text.split("|"):
                term = "".join(keyword.lower().split())
                key = "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in term)
                if not key:
                    continue
                weight = 0 if element.get("type") == "tts" else 10
                yield "emoji", key, symbol, weight, ""
                if term in readings:
                    yield "emoji", readings[term][1], symbol, weight + 1, ""


def japanese(source, readings, supplements=(), orthography=None):
    simplified = translations(source("TSCharacters.txt"))
    traditional = translations(source("JPShinjitaiCharacters.txt"))
    orthography = orthography or {}
    spellings = {}
    for word, syllables, _ in mandarin(source):
        spellings.setdefault(word, "".join(syllables))
    han = re.compile("[㐀-鿿]{1,8}")
    next_words = {}
    # Inflected forms retain the source's distinct left and right classes.
    classes = source("id.def").read_text(encoding="utf-8").splitlines()
    if any(int(line.split(" ", 1)[0]) != i for i, line in enumerate(classes)):
        raise ValueError("Non-contiguous Japanese class IDs")
    noun_id = next((str(i) for i, line in enumerate(classes) if "名詞,一般" in line), "1851")
    with source("connection_single_column.txt").open() as f:
        if int(f.readline()) != len(classes):
            raise ValueError("Inconsistent Japanese matrix size")
    kana = re.compile("[ぁ-ゖァ-ヺー]{1,64}")
    for name in [f"dictionary{i:02}.txt" for i in range(10)] + ["suffix.txt"]:
        with source(name).open(encoding="utf-8") as f:
            for line in f:
                reading, left, right, weight, text, *labels = line.rstrip("\r\n").split("\t")
                if not kana.fullmatch(reading) or not text or text.strip() != text or "  " in text:
                    continue
                if int(left) >= len(classes) or int(right) >= len(classes):
                    raise ValueError(f"Invalid class in {name}")
                value = int(weight) + orthography.get((reading, text), 0)
                yield "ja", reading, text, value, f"{left}\t{right}"
                if value <= 6000 and len(text) <= 12:
                    if text not in readings or value < readings[text][0]:
                        readings[text] = value, reading
                if value < 3800 and 1 <= len(text) <= 6 and not text.isascii():
                    category = classes[int(left)].split(" ", 1)[1].split(",")[0]
                    if category in ("名詞", "動詞", "形容詞", "助詞", "助動詞", "接続詞"):
                        next_words.setdefault(category, []).append((value, text, reading, left, right))
                if value > 7200 or 1921 <= int(left) <= 1924 or not han.fullmatch(text):
                    continue
                zh = text.translate(traditional).translate(simplified)
                code = spellings.get(zh) or "".join(spellings.get(c, "?") for c in zh)
                if code.isascii() and code.isalpha():
                    yield "jpinyin", reading, text, value, code
    for reading, text, value in supplements:
        if not kana.fullmatch(reading) or not text or text.strip() != text or "  " in text:
            continue
        yield "ja", reading, text, value, f"{noun_id}\t{noun_id}"
    for group in next_words.values():
        for weight, text, reading, left, right in sorted(group)[:256]:
            yield "jaNext", reading, text, weight, f"{left}\t{right}"


def english(source):
    for line in source("EnglishGlideLexicon.txt").read_text(encoding="utf-8").splitlines():
        word, frequency = line.split("\t")
        if re.fullmatch("[a-zA-Z]+(?:'[a-zA-Z]+)*", word) and 2 <= len(word) <= 32:
            key = word.lower().replace("'", "")
            yield "latin", key, word, int(frequency) * 23, ""


def jamo(word):
    split = dict(zip("ㅘㅙㅚㅝㅞㅟㅢㄳㄵㄶㄺㄻㄼㄽㄾㄿㅀㅄ",
                     "ㅗㅏ ㅗㅐ ㅗㅣ ㅜㅓ ㅜㅔ ㅜㅣ ㅡㅣ ㄱㅅ ㄴㅈ ㄴㅎ ㄹㄱ ㄹㅁ ㄹㅂ ㄹㅅ ㄹㅌ ㄹㅍ ㄹㅎ ㅂㅅ".split()))
    keys = []
    for char in word:
        body, tail = divmod(ord(char) - 0xac00, 28)
        lead, medial = divmod(body, 21)
        keys.append("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ"[lead])
        for item in ("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ"[medial],
                     " ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ"[tail]):
            if item != " ":
                keys.append(split.get(item, item))
    return "".join(keys)


def korean(source):
    import gzip
    import msgpack
    import struct
    import zipfile
    with zipfile.ZipFile(source("wordfreq-3.1.1-py3-none-any.whl")) as archive:
        buckets = msgpack.unpackb(gzip.decompress(archive.read("wordfreq/data/small_ko.msgpack.gz")))
    hangul = re.compile("[가-힣]{1,12}")
    freq = {word: rank * 22 for rank, bucket in enumerate(buckets[1:])
            for word in bucket if hangul.fullmatch(word)}
    with zipfile.ZipFile(source("python_mecab_ko_dic-2.1.1.post2-py3-none-any.whl")) as archive:
        data = archive.read("mecab_ko_dic/dictionary/sys.dic")
    entries, _, _, trie_size, token_size = struct.unpack_from("<5I", data, 12)
    tokens = 72 + trie_size
    nouns = {}
    for index in range(entries):
        weight, offset = struct.unpack_from("<hI", data, tokens + 16 * index + 6)
        start = tokens + token_size + offset
        fields = data[start:data.index(b"\0", start)].decode("utf-8").split(",")
        if len(fields) < 4 or not hangul.fullmatch(fields[3]):
            continue
        word = fields[3]
        if fields[0] in ("NNG", "NNP", "NP"):
            nouns[word] = min(nouns.get(word, 50000), max(1, weight))
        elif fields[0] in ("VV", "VA"):
            freq.setdefault(word + "다", 15000 + max(0, weight))
    for word, weight in sorted(nouns.items(), key=lambda pair: (pair[1], pair[0]))[:32000]:
        freq.setdefault(word, 13000 + weight)
    for word, cost in freq.items():
        yield "korean", word, word, cost, jamo(word)
        if word in nouns:
            yield "koNoun", word, word, cost, jamo(word)


def records(layouts, source, scheme, zh_supplements=(), zh_downweights=None,
            zh_glyphs=None, ja_supplements=(), ja_orthography=None, zh_downweight_hashes=None):
    if "korean" in layouts:
        yield from korean(source)
    readings = {} if "ja" in layouts else None
    if "ja" in layouts:
        yield from japanese(source, readings, ja_supplements, ja_orthography)
    if layouts.intersection(("ja", "korean", "english")) and "zh" not in layouts:
        yield from english(source)
    yield from emoji_words(source, readings, bool(layouts.intersection(ZH)))
    if not layouts.intersection(LAYOUTS):
        return
    # Conversion tables are data, compiled to the same lookup format. Keep
    # phrase and character rules separate where the second pass needs them.
    for mode, names in {"s2t": ["STCharacters", "STPhrases"], "t2s": ["TSCharacters"],
                        "tw": ["TWPhrases"], "twvar": ["TWVariants"],
                        "hk": ["HKVariants", "HKVariantsPhrases"]}.items():
        for name in names:
            for line in source(name + ".txt").read_text(encoding="utf-8").splitlines():
                if line.startswith("#") or "\t" not in line:
                    continue
                key, values = line.split("\t", 1)
                if key and values.split() and not any(c.isspace() for c in key):
                    yield mode, key, values.split()[0], 0, ""
    if "zh" in layouts:
        yield from english(source)
    if layouts.intersection(ZH):
        phonetics = set()
        for text, syllables, weight in mandarin(source, zh_supplements, zh_downweights, zh_glyphs, zh_downweight_hashes):
            reading = " ".join(syllables)
            if "zh" in layouts:
                yield "zh", reading, text, weight, ""
                if len(syllables) > 1:
                    yield "initials", reading, text, weight, " ".join(s[0] for s in syllables)
            if "nineKey" in layouts:
                yield "nineKey", reading, text, weight, reading.translate(DIGITS)
            if "shuangpin" in layouts:
                phonetics.update(syllables)
                keys = [double_pinyin(s, scheme) for s in syllables]
                if all(keys):
                    yield "shuangpin", reading, text, weight, " ".join(keys)
            if "bopomofo" in layouts:
                keys = [zhuyin(s) for s in syllables]
                if all(keys):
                    yield "bopomofo", reading, text, weight, " ".join(keys)
        # A runtime scheme reuses Mandarin words and frequencies. Index only
        # the syllable codes instead of duplicating every phrase six times.
        if "zh" in layouts and "shuangpin" in layouts:
            for name in sorted(FINALS):
                for syllable in sorted(phonetics):
                    code = double_pinyin(syllable, name)
                    if len(code) == 2:
                        yield "spCode", syllable, code, 0, name
                    alt = double_pinyin_alternate(syllable, name)
                    if len(alt) == 2 and alt != code:
                        yield "spCode", syllable, alt, 1, name
    if layouts.intersection(("cangjie", "quick")):
        freq = counts(source("essay.txt"))
        shapes = {}
        for name in ("cangjie5.base.dict.yaml", "quick5.supplement.dict.yaml"):
            for text, code, _ in table(source(name)):
                if not re.fullmatch("[a-z]+", code):
                    continue
                weight = cost(freq.get(text, 1))
                if len(text) == 1 and name.startswith("cangjie"):
                    shapes.setdefault(text, code)
                if "cangjie" in layouts and name.startswith("cangjie"):
                    yield "cangjie", code, text, weight, ""
                if "quick" in layouts:
                    yield "quick", code, text, weight, code[0] + code[-1] if len(code) > 1 else code
        # Preserve character boundaries in frequent compounds. Exclude
        # very short codes that would collide with single radical keys.
        for text, n in freq.items():
            if n < 500 or not 2 <= len(text) <= 6 or not all(c in shapes for c in text):
                continue
            parts = [shapes[c] for c in text]
            for mode in ("cangjie", "quick"):
                if mode not in layouts:
                    continue
                if mode == "quick":
                    parts = [s[0] + s[-1] if len(s) > 1 else s for s in parts]
                if sum(map(len, parts)) >= 3:
                    yield mode, " ".join(parts), text, cost(n), " ".join(parts)
    if "wubi" in layouts:
        for text, code, weight in table(source("wubi86.dict.yaml")):
            if re.fullmatch("[a-z]+", code) and not code.startswith("z"):
                yield "wubi", code, text, cost(int(weight) / 100 if weight.isdigit() else 1), ""
    if "jyutping" in layouts:
        freq = counts(source("essay-cantonese.txt"))
        general = counts(source("essay.txt"))
        chars = {}
        emitted_jyut = set()

        def emit_jyutping(reading, text, total_cost):
            parts = reading.split()
            canonical = " ".join(re.sub("[1-6]", "", p) for p in parts)
            if (text, reading, canonical) not in emitted_jyut:
                emitted_jyut.add((text, reading, canonical))
                yield "jyutping", reading, text, total_cost, canonical
            if len(parts) <= 5:
                per_forms = [jyutping_forms(p) for p in parts]
                # Full-syllable variants derived from Rime speller algebra (eo/oe, aa/a, y/jy, etc.)
                alt_keys = []
                if len(parts) == 1:
                    alt_keys.extend(per_forms[0][1:])
                elif total_cost <= 14500:
                    all_alt = " ".join(f[1] if len(f) > 1 else f[0] for f in per_forms)
                    if all_alt != canonical:
                        alt_keys.append(all_alt)
                    if len(parts) == 2 and total_cost <= 12500:
                        for idx, forms in enumerate(per_forms):
                            if len(forms) > 1:
                                variant = " ".join(f[0] if i != idx else forms[1] for i, f in enumerate(per_forms))
                                if variant != canonical and variant not in alt_keys:
                                    alt_keys.append(variant)
                                    break
                for variant in alt_keys:
                    if (text, reading, variant) not in emitted_jyut:
                        emitted_jyut.add((text, reading, variant))
                        yield "jyutping", reading, text, total_cost + 200, variant
                if (len(parts) == 2 and total_cost <= 11500) or (len(parts) >= 3 and total_cost <= 12800):
                    init_canon = " ".join(f[0][0] for f in per_forms)
                    init_y = " ".join(("y" if any(s.startswith("y") for s in f) else f[0][0]) for f in per_forms)
                    for abbr in (init_canon, init_y):
                        if abbr and (text, abbr) not in emitted_jyut:
                            emitted_jyut.add((text, abbr))
                            yield "jyutping", reading, text, total_cost + 4500, abbr

        for name in ("jyut6ping3.chars.dict.yaml", "jyut6ping3.words.dict.yaml"):
            for text, reading, weight in table(source(name)):
                if not re.fullmatch(r"[a-z]+[1-6]( [a-z]+[1-6])*", reading):
                    continue
                penalty = 0
                if weight.endswith("%") and weight[:-1].isdigit():
                    penalty = round(-1000 * math.log(max(int(weight[:-1]), 1) / 100))
                if len(text) == 1:
                    old = chars.get(text)
                    if old is None or penalty < old[0]:
                        chars[text] = (penalty, reading)
                n = freq.get(text, 1)
                if len(text) > 1:
                    n += general.get(text, 0) / 5
                weight = cost(n)
                if len(text) == 2 and all(c in chars for c in text):
                    # A listed Cantonese word gets one bit of evidence over
                    # an arbitrary concatenation of independently common Hanzi.
                    independent = sum(cost(freq.get(c, 1)) for c in text)
                    weight = min(weight, max(1, independent - round(1000 * math.log(2))))
                yield from emit_jyutping(reading, text, weight + penalty)
        for text, frequency in freq.items():
            if 2 <= len(text) <= 6 and all(c in chars for c in text):
                reading = " ".join(chars[c][1] for c in text)
                # The regional corpus dominates; written Chinese supplies
                # a weaker prior for place names and less frequent phrases.
                weight = cost(frequency + general.get(text, 0) / 5)
                yield from emit_jyutping(reading, text, weight)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--fetch", action="store_true")
    parser.add_argument("--layouts", nargs="+", choices=LAYOUTS + ("ja", "korean", "english"), default=LAYOUTS)
    parser.add_argument("--scheme", choices=FINALS, default="flypy")
    parser.add_argument("--zh-supplement", type=Path, action="append", default=[])
    parser.add_argument("--zh-downweights", type=Path, action="append", default=[])
    parser.add_argument("--zh-downweight-hashes", type=Path, action="append", default=[])
    parser.add_argument("--zh-soft-downweight-hashes", type=Path, action="append", default=[])
    parser.add_argument("--zh-glyphs", type=Path)
    parser.add_argument("--ja-supplement", type=Path, action="append", default=[])
    parser.add_argument("--ja-orthography", type=Path)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    zh_supplements = load_zh_supplements(args.zh_supplement)
    zh_downweights = load_zh_downweights(args.zh_downweights)
    zh_downweight_hashes = load_zh_downweight_hashes(args.zh_downweight_hashes, args.zh_soft_downweight_hashes)
    zh_glyphs = load_glyph_ranges(args.zh_glyphs)
    ja_supplements = load_ja_supplements(args.ja_supplement)
    ja_orthography = load_ja_orthography(args.ja_orthography)
    stats = Counter()
    sources = {}

    def source(name):
        sources[name] = SOURCES[name]
        return checked(args.cache, name, args.fetch)

    with tempfile.NamedTemporaryFile("w", encoding="utf-8") as tmp:
        for layout, reading, text, weight, keys in records(
                set(args.layouts), source, args.scheme, zh_supplements, zh_downweights,
                zh_glyphs, ja_supplements, ja_orthography, zh_downweight_hashes):
            if len(reading if layout == "ja" else keys or reading) > 64 or len(text.encode()) > 255 or len(reading.encode()) > 255:
                stats["too_long"] += 1
                continue
            tmp.write(f"{layout}\t{reading}\t{text}\t{weight}" + ("\t" + keys if keys else "") + "\n")
            stats[layout] += 1
        tmp.flush()
        command = [args.compiler.resolve(), tmp.name, args.output]
        if "ja" in args.layouts:
            command.append(source("connection_single_column.txt"))
        subprocess.run(command, check=True)
    manifest = dict(sources=sources, scheme=args.scheme, input_counts=dict(stats),
                    sha256=hashlib.sha256(args.output.read_bytes()).hexdigest())
    args.output.with_suffix(".json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    print(dict(stats), manifest["sha256"])


if __name__ == "__main__":
    main()
