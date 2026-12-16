"""Compile source text into Vime language packs. Only --fetch accesses GitHub or PyPI."""
import argparse
from collections import Counter, defaultdict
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
import urllib.request
import zipfile

DATA = Path(__file__).resolve().parents[1] / "data"
SOURCES = json.loads((DATA / "sources.json").read_text())
FINALS = json.loads((DATA / "shuangpin.json").read_text())
FINALS["sogou"] = FINALS["mspy"]
DIGITS = str.maketrans("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999")
ZH = ("zh", "nineKey", "shuangpin", "bopomofo")
LAYOUTS = ZH + ("cangjie", "quick", "wubi", "jyutping")


def is_extended_cjk(text):
    """True when any character sits in CJK Extension A..J or Compatibility blocks."""
    for ch in text:
        cp = ord(ch)
        if (0x3400 <= cp <= 0x4DBF or 0xF900 <= cp <= 0xFAFF or
                0x20000 <= cp <= 0x2A6DF or 0x2A700 <= cp <= 0x2B73F or
                0x2B740 <= cp <= 0x2B81F or 0x2B820 <= cp <= 0x2CEAF or
                0x2CEB0 <= cp <= 0x2EBEF or 0x2EBF0 <= cp <= 0x2EE5F or
                0x2F800 <= cp <= 0x2FA1F or 0x30000 <= cp <= 0x3134F or
                0x31350 <= cp <= 0x323AF or 0x323B0 <= cp <= 0x3347F):
            return True
    return False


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
    if not dest.is_file() and fetch and "url" in spec:
        cache.mkdir(parents=True, exist_ok=True)
        request = urllib.request.Request(spec["url"], headers={"User-Agent": "Vime-language-pack"})
        with urllib.request.urlopen(request, timeout=180) as response:
            content = response.read()
        if hashlib.sha256(content).hexdigest() != spec["sha256"]:
            raise ValueError(f"Unexpected download: {name}")
        with tempfile.NamedTemporaryFile(dir=cache, delete=False) as f:
            f.write(content)
            tmp_path = Path(f.name)
        tmp_path.replace(dest)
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


def zh_cost(frequency):
    return max(1, round(1000 * math.log(100_000_000 / max(1e-4, frequency))))


TOP_FREQUENCY = 2.8e6
FLOOR_WORD = 0.3
FLOOR_CHAR = 0.05
IN_WORD_SHARE = 0.02
SOURCE_SHARES = {"tencent": 0.5, "essay": 0.35, "changyong": 0.15}
TENCENT_LIMIT = 400_000
TENCENT_LENGTH = 6
MAX_WORD_LENGTH = 10
DOMINANT_READING = 0.9
SUPPLEMENT_SHARE = 0.05
COLLOCATION_SHARE = 0.3
NEW_WORD_FREQUENCY = 180.0
BANGUMI_BASE = 0.4
BANGUMI_EXPONENT = 0.4
BANGUMI_TOP = 30.0
BANGUMI_TWO_CHARACTERS = 50
WANXIANG_CHAR_FREQ_RANGE = (0.015, 0.045)
WANXIANG_DOMAIN_FREQ_RANGE = (0.35, 3.0)
EXTRA_READINGS = {
    ("这", "zhei"): 0.05, ("那", "nei"): 0.03, ("哪", "nei"): 0.03,
    ("嗯", "en"): 1.0, ("诶", "ei"): 1.0, ("欸", "ei"): 0.3,
    ("忒", "tei"): 0.1, ("忒", "te"): 0.3, ("欻", "chua"): 0.3, ("挼", "rua"): 1.0,
    ("覅", "fiao"): 1.0, ("鞥", "eng"): 1.0, ("黁", "nun"): 1.0, ("𰻞", "biang"): 1.0,
}


def numbered_syllable(text):
    text = re.sub(r"[0-9]", "", text.strip().lower()).replace("u:", "v")
    return re.sub(r"^([nl])ue$", r"\1ve", text) or None


def rank_scale(ranked, reference):
    values = sorted(reference.values(), reverse=True)
    last = len(values)
    if not last:
        return {}
    return {word: values[rank] if rank < last else values[-1] * last / (rank + 1)
            for rank, word in enumerate(ranked)}


def map_wanxiang_weight(raw_weight, max_weight, freq_min, freq_max):
    if raw_weight <= 1 or max_weight <= 1:
        return freq_min
    ratio = math.log(raw_weight) / math.log(max_weight)
    return freq_min + (freq_max - freq_min) * max(0.0, min(1.0, ratio))


def load_zh_collocations(paths):
    phrases = {}
    for path in paths or ():
        total, counts_map = None, {}
        for line in path.read_text(encoding="utf-8").splitlines():
            if line.startswith("# words: "):
                total = int(line[len("# words: "):])
            elif line and not line.startswith("#") and "\t" in line:
                gram, count = line.split("\t", 1)
                counts_map[tuple(gram.split(" "))] = int(count)
        if total:
            for gram, count in counts_map.items():
                f = count / total * 1e8 * COLLOCATION_SHARE
                if f > phrases.get(gram, 0.0):
                    phrases[gram] = f
    return phrases


def load_zh_web_collocations(paths):
    phrases = {}
    for path in paths or ():
        for line in path.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#") and "\t" in line:
                gram, freq = line.split("\t", 1)
                f = float(freq)
                key = tuple(gram.split(" "))
                if f > phrases.get(key, 0.0):
                    phrases[key] = f
    return phrases


def load_zh_bangumi(paths):
    pairs = []
    for path in paths or ():
        for line in path.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#") and "\t" in line:
                name, collects = line.split("\t", 1)
                pairs.append((name, int(collects)))
    return pairs


def load_zh_downweight_tables(hard_paths, soft_paths):
    hard = set()
    soft = {}
    for path in soft_paths or ():
        for line in path.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#") and "\t" in line:
                digest, factor = line.split("\t", 1)
                soft[digest.strip()] = float(factor)
    for path in hard_paths or ():
        for line in path.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#"):
                hard.add(line.strip())
    return hard, soft


def downweight_digest(word):
    return hashlib.sha256((DOWNWEIGHT_SALT + word).encode("utf-8")).hexdigest()[:16]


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


def load_ja_preferred(path):
    preferred_map = {}
    if not path:
        return preferred_map
    for item in json.loads(path.read_text(encoding="utf-8")):
        reading = item.get("reading", "")
        preferred = item.get("preferred", "")
        authority = item.get("authority", "")
        alts = tuple(a for a in item.get("alternatives", ()) if a and a != preferred)
        if not reading or not preferred or not alts:
            continue
        if preferred == reading and authority != "atejiGuidance":
            continue
        weight = float(item.get("weight", 1.0))
        bonus = min(350, max(100, round(weight * 200)))
        prev = preferred_map.get((reading, preferred))
        if prev:
            bonus = max(bonus, prev[0])
            alts = tuple(dict.fromkeys(prev[1] + alts))
        preferred_map[(reading, preferred)] = (bonus, alts)
    return preferred_map


def _load_zh_characters(source):
    readings = {}
    for line in source("kTGHZ2013.txt").read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if not line or ":" not in line:
            continue
        code, values = line.split(":", 1)
        char = chr(int(code[2:], 16))
        spelled = [toneless(v) for v in values.split(",")]
        readings[char] = list(dict.fromkeys(s for s in spelled if s))
    primary = {}
    for line in source("kMandarin_8105.txt").read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if not line or ":" not in line:
            continue
        code, value = line.split(":", 1)
        spelled = toneless(value.split(",")[0])
        if spelled:
            primary[chr(int(code[2:], 16))] = spelled
    pinlu = defaultdict(dict)
    supplement = {}
    with zipfile.ZipFile(source("Unihan.zip")) as archive:
        for line in archive.read("Unihan_Readings.txt").decode("utf-8").splitlines():
            if "\tkXHC1983\t" in line:
                code, _, values = line.split("\t")
                char = chr(int(code[2:], 16))
                if char in readings:
                    spelled = [toneless(v) for v in re.findall(r":(\S+)", values)]
                    extra = [s for s in dict.fromkeys(spelled) if s and s not in readings[char]]
                    if extra:
                        supplement[char] = extra
                continue
            if "\tkHanyuPinlu\t" not in line:
                continue
            code, _, values = line.split("\t")
            for match in re.finditer(r"(\S+)\((\d+)\)", values):
                spelled = toneless(match.group(1))
                if spelled:
                    counts_map = pinlu[chr(int(code[2:], 16))]
                    counts_map[spelled] = counts_map.get(spelled, 0) + int(match.group(2))
    return readings, primary, pinlu, supplement


def _load_zh_phrases(path, charset, valid):
    phrases = defaultdict(list)
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.split("#", 1)[0].strip()
        if ":" not in line:
            continue
        word, values = line.split(":", 1)
        word = word.strip()
        spelled = tuple(toneless(v) for v in values.split())
        if (len(word) < 2 or len(word) != len(spelled) or any(c not in charset for c in word)
                or any(s not in valid for s in spelled)):
            continue
        if spelled not in phrases[word]:
            phrases[word].append(spelled)
    return phrases


def _load_tencent(path, charset):
    words, seen = [], set()
    for raw in path.read_bytes().split(b"\n"):
        word = raw.decode("gb18030", "replace").strip()
        if word and word not in seen and all(c in charset for c in word):
            seen.add(word)
            words.append(word)
    return words


def _load_changyong(path, charset, valid):
    out = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        parts = line.strip().split("\t")
        if len(parts) != 3 or not parts[2].isdigit() or any(c not in charset for c in parts[0]):
            continue
        word, spelled = parts[0], tuple(numbered_syllable(v) for v in parts[1].split("'"))
        readings_list, rank = out.get(word, ([], int(parts[2])))
        if len(spelled) == len(word) and all(v in valid for v in spelled):
            if spelled not in readings_list:
                readings_list.append(spelled)
        out[word] = (readings_list, min(rank, int(parts[2])))
    return out


def _load_opencc_t2s(path):
    t2s = defaultdict(set)
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if not line or "\t" not in line:
            continue
        simp, trads = line.split("\t", 1)
        if len(simp) != 1:
            continue
        for trad in trads.split():
            if len(trad) == 1 and trad != simp:
                t2s[trad].add(simp)
    return t2s


def _parse_wanxiang(path, valid):
    in_body = False
    rows = []
    for raw in path.read_text(encoding="utf-8").splitlines():
        if not in_body:
            if raw.strip() == "...":
                in_body = True
            continue
        line = raw.split("#", 1)[0].strip()
        if not line or "\t" not in line:
            continue
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        text = parts[0].strip()
        raw_pinyin = parts[1].strip()
        raw_weight = int(parts[2]) if len(parts) >= 3 and parts[2].strip().isdigit() else 1
        spelled = tuple(toneless(token) for token in raw_pinyin.split())
        if not text or len(spelled) != len(text) or any(s not in valid for s in spelled):
            continue
        rows.append((text, spelled, raw_weight))
    return rows


def mandarin_spellings(source):
    """Lightweight Mandarin word -> joined pinyin map for Japanese pinyin-kanji lookup."""
    readings = {}
    for name in ("kMandarin_8105.txt", "kTGHZ2013.txt"):
        for line in source(name).read_text(encoding="utf-8").splitlines():
            m = re.match(r"U\+([0-9A-F]+):\s+([^\s#]+)", line)
            if not m:
                continue
            char = chr(int(m[1], 16))
            spelled = toneless(m[2].split(",")[0])
            if spelled:
                readings.setdefault(char, spelled)
    spellings = dict(readings)
    for name in ("pinyin.txt", "cc_cedict.txt"):
        for line in source(name).read_text(encoding="utf-8").splitlines():
            if line.startswith("#") or ":" not in line:
                continue
            word, value = line.split(":", 1)
            word = word.strip()
            parts = [toneless(item) for item in value.split()]
            if len(parts) == len(word) and all(parts):
                spellings.setdefault(word, "".join(parts))
    return spellings


def mandarin(source, supplements=(), downweights=None, glyph_ranges=None, downweight_hashes=None,
             collocations=None, web_collocations=None, bangumi=None,
             hard_downweight_hashes=None, soft_downweight_factors=None,
             tencent_limit=TENCENT_LIMIT):
    readings, primary, pinlu, supplement = _load_zh_characters(source)
    charset = set(readings)
    for char, spelled in EXTRA_READINGS:
        if spelled not in readings.setdefault(char, []):
            readings[char].append(spelled)
    valid = {s for values in readings.values() for s in values} - {"m", "n", "ng", "hm", "hng"}
    for char in list(readings):
        readings[char] = [s for s in readings[char] if s in valid]
        if not readings[char]:
            del readings[char]
    standard = {char: list(values) for char, values in readings.items()}
    phrases = _load_zh_phrases(source("pinyin.txt"), charset, valid)
    cedict = _load_zh_phrases(source("cc_cedict.txt"), charset, valid)

    raw_essay = counts(source("essay-zh-hans.txt"))
    raw_essay.update(time_phrases(raw_essay, counts(source("essay.txt")), translations(source("TSCharacters.txt"))))
    top_essay = max(raw_essay.values())
    essay = {word: count * TOP_FREQUENCY / top_essay for word, count in raw_essay.items()}

    tencent_order = _load_tencent(source("tencent-ailab-embedding-zh-d200-v0.2.0-key.txt"), charset)
    changyong = _load_changyong(source("modern-chinese-common-words.txt"), charset, valid)

    freq_sources = {"essay": essay}
    for name, ranked in (("tencent", tencent_order),
                         ("changyong", sorted(changyong, key=lambda w: changyong[w][1]))):
        scaled = {}
        for single in (True, False):
            subset = [w for w in ranked if (len(w) == 1) == single]
            reference = {w: f for w, f in essay.items() if (len(w) == 1) == single}
            scaled.update(rank_scale(subset, reference))
        freq_sources[name] = scaled
    tencent_rank = {}
    for word in tencent_order:
        if len(word) > 1:
            tencent_rank[word] = len(tencent_rank)

    def frequency(word):
        found = {name: table_map[word] for name, table_map in freq_sources.items() if word in table_map}
        if not found:
            return None
        total = sum(SOURCE_SHARES[name] for name in found)
        return math.exp(sum(SOURCE_SHARES[name] * math.log(f) for name, f in found.items()) / total)

    def share(char):
        values = standard[char]
        counts_map = pinlu.get(char)
        if counts_map and any(counts_map.get(s) for s in values):
            total = sum(counts_map.get(s, 0) for s in values) + len(values)
            return {s: (counts_map.get(s, 0) + 1) / total for s in values}
        main = primary.get(char, values[0])
        main = main if main in values else values[0]
        rest = (1 - 0.85) / max(1, len(values) - 1)
        return {s: 0.85 if s == main else rest for s in values}

    best = {char: max(share(char).items(), key=lambda item: item[1])[0] for char in readings if readings[char]}
    dominant = {char: reading for char in readings for reading, value in share(char).items()
                if len(standard[char]) == 1 or value >= DOMINANT_READING}

    def known_readings(word):
        return phrases.get(word) or (changyong[word][0] if word in changyong else None) or cedict.get(word)

    def inferred_reading(word):
        parts, start = [], 0
        while start < len(word):
            for end in range(min(len(word), start + MAX_WORD_LENGTH), start + 1, -1):
                found = known_readings(word[start:end])
                if found:
                    parts.extend(found[0])
                    start = end
                    break
            else:
                if word[start] not in dominant:
                    return None
                parts.append(dominant[word[start]])
                start += 1
        return tuple(parts)

    downweights = downweights or set()
    hard_hashes = set(hard_downweight_hashes or ())
    soft_factors = dict(soft_downweight_factors or ())
    legacy_penalties = {}
    if downweight_hashes and not hard_hashes and not soft_factors:
        for digest, penalty in downweight_hashes.items():
            if penalty > 0:
                legacy_penalties[digest] = math.exp(-penalty / 1000.0)

    def is_hard_downweighted(word):
        return word in downweights or (hard_hashes and downweight_digest(word) in hard_hashes)

    def apply_downweight(word, freq, floor=FLOOR_WORD):
        if is_hard_downweighted(word):
            return floor
        if soft_factors or legacy_penalties:
            digest = downweight_digest(word)
            if digest in soft_factors:
                return max(floor, freq * soft_factors[digest])
            if digest in legacy_penalties:
                return max(floor, freq * legacy_penalties[digest])
        return freq

    words = {}
    candidates = {w for w in essay if len(w) > 1} | {w for w in changyong if len(w) > 1}
    candidates |= {w for w, rank in tencent_rank.items() if rank < tencent_limit and len(w) <= TENCENT_LENGTH
                   and (len(w) > 2 or w in phrases or w in cedict)}
    for word in candidates:
        if len(word) > MAX_WORD_LENGTH:
            continue
        spellings = known_readings(word)
        if not spellings:
            reading = inferred_reading(word)
            if not reading:
                continue
            spellings = [reading]
        f = frequency(word)
        if f is None:
            continue
        words[word] = (list(spellings), apply_downweight(word, f))

    in_word = defaultdict(lambda: defaultdict(float))
    for word, (spellings, f) in words.items():
        for spelled in spellings:
            for char, s in zip(word, spelled):
                in_word[char][s] += f / len(spellings)

    entries = {}
    for char, values in readings.items():
        standalone = frequency(char) or FLOOR_CHAR
        shares = share(char)
        for s in values:
            f = standalone * shares[s] + IN_WORD_SHARE * in_word[char].get(s, 0.0)
            if (char, s) in EXTRA_READINGS:
                f = standalone * EXTRA_READINGS[char, s]
            entries[char, (s,)] = max(f, FLOOR_CHAR)
        for s in supplement.get(char, []):
            if s in valid and (char, (s,)) not in entries:
                entries[char, (s,)] = max(standalone * SUPPLEMENT_SHARE + IN_WORD_SHARE * in_word[char].get(s, 0.0),
                                          FLOOR_CHAR)

    merged_collocations = dict(collocations or {})
    for gram, f in (web_collocations or {}).items():
        if f > merged_collocations.get(gram, 0.0):
            merged_collocations[gram] = f
    for gram, f in merged_collocations.items():
        text = "".join(gram)
        if len(text) > MAX_WORD_LENGTH:
            continue
        if text in words:
            words[text] = (words[text][0], apply_downweight(text, max(f, words[text][1])))
        elif not is_hard_downweighted(text):
            parts = []
            ok = True
            for w in gram:
                if w in words:
                    parts.extend(words[w][0][0])
                elif len(w) == 1 and w in best:
                    parts.append(best[w])
                else:
                    inf = inferred_reading(w)
                    if not inf:
                        ok = False
                        break
                    parts.extend(inf)
            if ok and len(parts) == len(text):
                words[text] = ([tuple(parts)], apply_downweight(text, f))

    for word, collects in (bangumi or ()):
        if word in words or len(word) < 2 or len(word) > MAX_WORD_LENGTH or not all(c in charset for c in word):
            continue
        if (len(word) == 2 and collects < BANGUMI_TWO_CHARACTERS) or is_hard_downweighted(word):
            continue
        spellings = list(known_readings(word) or [])
        if not spellings:
            inf = inferred_reading(word)
            spellings = [inf] if inf else []
            if all(c in dominant for c in word):
                plain = tuple(dominant[c] for c in word)
                if plain not in spellings:
                    spellings.append(plain)
        if spellings:
            f = min(BANGUMI_TOP, BANGUMI_BASE * (1 + collects) ** BANGUMI_EXPONENT) * len(spellings)
            words[word] = (spellings, apply_downweight(word, f))

    for word, syllables, sup_freq in supplements:
        if not 2 <= len(word) <= 12 or not all(s in valid for s in syllables):
            continue
        spellings, f = words.get(word, ([], 0.0))
        if syllables not in spellings:
            spellings = spellings + [syllables]
        target_f = NEW_WORD_FREQUENCY * (sup_freq / 5000.0)
        next_f = apply_downweight(word, max(f, target_f * len(spellings)),
                                  floor=FLOOR_WORD * len(spellings) if is_hard_downweighted(word) else FLOOR_WORD)
        words[word] = (spellings, next_f)

    for word, (spellings, f) in words.items():
        for spelled in spellings:
            entries[word, spelled] = apply_downweight(word, f / len(spellings))

    # Wanxiang supplementary Simplified characters (outside the 8105 table).
    t2s = _load_opencc_t2s(source("STCharacters.txt"))
    existing_chars = set(readings)
    zi_rows = [(ch, code, w) for ch, code, w in _parse_wanxiang(source("wanxiang_zi.dict.yaml"), valid) if len(ch) == 1]
    known_simplified = existing_chars | {ch for ch, _, _ in zi_rows}
    kept_zi = {}
    for ch, code, w in zi_rows:
        if ch in existing_chars or not glyphs_supported(ch, glyph_ranges):
            continue
        simps = t2s.get(ch)
        if simps and any(s in known_simplified for s in simps):
            continue
        prev = kept_zi.get((ch, code))
        if prev is None or w > prev:
            kept_zi[ch, code] = w
    max_zi = max(kept_zi.values(), default=1)
    extra_chars = set()
    for (ch, code), w in kept_zi.items():
        entries.setdefault((ch, code), map_wanxiang_weight(w, max_zi, *WANXIANG_CHAR_FREQ_RANGE))
        extra_chars.add(ch)
    full_charset = existing_chars | extra_chars

    # Wanxiang domain vocabularies (diming, mingren, yiren); existing words stay untouched.
    existing_words = set(words)
    for name in ("wanxiang_diming.dict.yaml", "wanxiang_mingren.dict.yaml", "wanxiang_yiren.dict.yaml"):
        best_pair = {}
        for text, code, w in _parse_wanxiang(source(name), valid):
            if len(text) < 2 or len(text) > MAX_WORD_LENGTH:
                continue
            if text in existing_words or is_hard_downweighted(text):
                continue
            if any(c not in full_charset for c in text):
                continue
            prev = best_pair.get((text, code))
            if prev is None or w > prev:
                best_pair[text, code] = w
        max_w = max(best_pair.values(), default=1)
        for (text, code), w in best_pair.items():
            entries[text, code] = apply_downweight(text, map_wanxiang_weight(w, max_w, *WANXIANG_DOMAIN_FREQ_RANGE))
            existing_words.add(text)

    for (text, syllables), f in entries.items():
        if not glyphs_supported(text, glyph_ranges):
            continue
        if len(text) > 1 and is_hard_downweighted(text):
            f = min(f, FLOOR_WORD)
        yield text, syllables, zh_cost(f)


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


# Proper-noun cost penalties and person-name POS exclusions for Japanese
# pinyin-kanji lookup, aligned with Scripts/build_pinyin_kanji_lookup.py.
JP_PINYIN_PERSON_IDS = {1921, 1922, 1923, 1999, 2040, 2041}
JP_PINYIN_PROPER_PENALTY = {
    1920: 1500,  # 名詞,固有名詞,一般
    1924: 1000, 1925: 1000, 1926: 1000, 1927: 1000,  # 地域 (places)
    1928: 0,     # 地域,国 (countries: 中国, 日本)
    1929: 2500,  # 組織 (organizations: 京急)
}
JP_PINYIN_JAPANESE_ONLY = set("畑畠辻込")


def japanese(source, readings, supplements=(), orthography=None, preferred=None):
    simplified = translations(source("TSCharacters.txt"))
    traditional = translations(source("JPShinjitaiCharacters.txt"))
    orthography = orthography or {}
    preferred = preferred or {}
    alt_targets = {}
    for pref_key, (_, alts) in preferred.items():
        for alt in alts:
            alt_targets.setdefault((pref_key[0], alt), []).append(pref_key)
    seen_preferred = set()
    best_alt = {}
    spellings = mandarin_spellings(source)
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
                raw_weight = int(weight)
                delta = orthography.get((reading, text), 0)
                if not delta and (reading, text) in preferred:
                    delta = -preferred[(reading, text)][0]
                    seen_preferred.add((reading, text))
                value = max(1, raw_weight + delta)
                if len(text) >= 4 and text.isascii() and text.isalpha() and text.isupper():
                    value += 400
                for pref_key in alt_targets.get((reading, text), ()):
                    prev = best_alt.get(pref_key)
                    if prev is None or raw_weight < prev[0]:
                        best_alt[pref_key] = (raw_weight, left, right)
                yield "ja", reading, text, value, f"{left}\t{right}"
                if value <= 6000 and len(text) <= 12:
                    if text not in readings or value < readings[text][0]:
                        readings[text] = value, reading
                if value < 3800 and 1 <= len(text) <= 6 and not text.isascii():
                    category = classes[int(left)].split(" ", 1)[1].split(",")[0]
                    if category in ("名詞", "動詞", "形容詞", "助詞", "助動詞", "接続詞"):
                        next_words.setdefault(category, []).append((value, text, reading, left, right))
                left_id = int(left)
                if value > 8600 or left_id in JP_PINYIN_PERSON_IDS or not han.fullmatch(text):
                    continue
                if any(c in JP_PINYIN_JAPANESE_ONLY for c in text):
                    continue
                jpinyin_cost = value + JP_PINYIN_PROPER_PENALTY.get(left_id, 0)
                if jpinyin_cost > 9000:
                    continue
                zh = text.translate(traditional).translate(simplified)
                code = spellings.get(zh) or "".join(spellings.get(c, "?") for c in zh)
                if code.isascii() and code.isalpha():
                    yield "jpinyin", reading, text, jpinyin_cost, code
    for reading, text, value in supplements:
        if not kana.fullmatch(reading) or not text or text.strip() != text or "  " in text:
            continue
        if (reading, text) in preferred:
            seen_preferred.add((reading, text))
        yield "ja", reading, text, value, f"{noun_id}\t{noun_id}"
    for (reading, pref_text), (bonus, _) in preferred.items():
        if (reading, pref_text) in seen_preferred or (reading, pref_text) in orthography:
            continue
        alt_info = best_alt.get((reading, pref_text))
        if not alt_info or not kana.fullmatch(reading) or not pref_text or pref_text.strip() != pref_text or "  " in pref_text:
            continue
        alt_weight, alt_left, alt_right = alt_info
        yield "ja", reading, pref_text, max(1, alt_weight - bonus), f"{alt_left}\t{alt_right}"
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
            zh_glyphs=None, ja_supplements=(), ja_orthography=None, zh_downweight_hashes=None,
            zh_collocations=None, zh_web_collocations=None, zh_bangumi=None,
            zh_hard_downweight_hashes=None, zh_soft_downweight_factors=None,
            zh_tencent_limit=TENCENT_LIMIT, ja_preferred=None):
    if "korean" in layouts:
        yield from korean(source)
    readings = {} if "ja" in layouts else None
    if "ja" in layouts:
        yield from japanese(source, readings, ja_supplements, ja_orthography, ja_preferred)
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
        for text, syllables, weight in mandarin(
                source, zh_supplements, zh_downweights, zh_glyphs, zh_downweight_hashes,
                collocations=zh_collocations, web_collocations=zh_web_collocations,
                bangumi=zh_bangumi, hard_downweight_hashes=zh_hard_downweight_hashes,
                soft_downweight_factors=zh_soft_downweight_factors,
                tencent_limit=zh_tencent_limit):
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
                if not re.fullmatch("[a-z]+", code) or is_extended_cjk(text):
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
            if re.fullmatch("[a-z]+", code) and not code.startswith("z") and not is_extended_cjk(text):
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
    parser.add_argument("--zh-collocations", type=Path, action="append", default=[])
    parser.add_argument("--zh-web-collocations", type=Path, action="append", default=[])
    parser.add_argument("--zh-bangumi", type=Path, action="append", default=[])
    parser.add_argument("--zh-tencent-limit", type=int, default=TENCENT_LIMIT)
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
    zh_collocations = load_zh_collocations(args.zh_collocations)
    zh_web_collocations = load_zh_web_collocations(args.zh_web_collocations)
    zh_bangumi = load_zh_bangumi(args.zh_bangumi)
    zh_downweights = load_zh_downweights(args.zh_downweights)
    zh_downweight_hashes = load_zh_downweight_hashes(args.zh_downweight_hashes, args.zh_soft_downweight_hashes)
    zh_hard_hashes, zh_soft_factors = load_zh_downweight_tables(args.zh_downweight_hashes, args.zh_soft_downweight_hashes)
    zh_glyphs = load_glyph_ranges(args.zh_glyphs)
    ja_supplements = load_ja_supplements(args.ja_supplement)
    ja_orthography = load_ja_orthography(args.ja_orthography)
    ja_preferred = load_ja_preferred(args.ja_orthography)
    stats = Counter()
    sources = {}

    def source(name):
        sources[name] = SOURCES[name]
        return checked(args.cache, name, args.fetch)

    with tempfile.NamedTemporaryFile("w", encoding="utf-8") as tmp:
        for layout, reading, text, weight, keys in records(
                set(args.layouts), source, args.scheme, zh_supplements, zh_downweights,
                zh_glyphs, ja_supplements, ja_orthography, zh_downweight_hashes,
                zh_collocations, zh_web_collocations, zh_bangumi,
                zh_hard_hashes, zh_soft_factors, args.zh_tencent_limit, ja_preferred):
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
