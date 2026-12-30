#!/usr/bin/env python3
"""Generates the Rime dictionaries for Vime's Chinese input.

    python3 Scripts/build_rime_dicts.py <output dir> [--cache DIR]

Writes three files into <output dir>:

  vime_pinyin.dict.yaml   simplified Chinese words and characters with full
                          pinyin and weights
  vime_english.dict.yaml  English words for mixed Chinese–English input
  SOURCE.txt              the pinned sources below

Scripts/build_rime_data.sh calls this and compiles the result. Every source is
fetched at a pinned revision (network required) and cached; only the generated
dictionaries are compiled into the app.

Sources and licenses:

  mozillazg/pinyin-data (MIT): the 8105 characters of 通用规范汉字表 with their
      readings (kTGHZ2013, from Unihan) and the most common reading of each
      (kMandarin_8105).
  Unihan kHanyuPinlu (Unicode License V3): reading counts, which split a
      polyphonic character's weight between its readings.
  Unihan kXHC1983 (Unicode License V3): readings from 现代汉语词典 that the
      standard table dropped, such as 晟 shèng and 侧 zhāi, kept at a low weight.
  mozillazg/phrase-pinyin-data (MIT): phrase readings (pinyin.txt), so a
      polyphonic character inside a word gets the word's reading. Its
      cc_cedict.txt, derived from CC-CEDICT (CC BY-SA 4.0), adds readings the
      MIT list lacks.
  Tencent AI Lab Embedding Corpus for Chinese Words and Phrases v0.2.0 (CC BY
      3.0): its 12 million words and phrases in order of frequency on the web,
      the main vocabulary and frequency source (its top 400,000 words of two
      to six characters). Tencent no longer hosts it;
      the vocabulary file is taken from a mirror pinned by SHA-256.
  rime/rime-essay-simp (LGPL-3.0): word counts of Rime's default vocabulary.
  现代汉语常用词表 (2008) as a word list with readings and frequency ranks
      (gist indiejoseph/eae09c673460aa0b56db; no license stated): readings,
      and frequencies from a balanced corpus.
  rspeer/wordfreq (data CC BY-SA 4.0): English word frequencies.
  en-wl/wordlist, the English Speller Database formerly SCOWL (MIT-like): the
      English vocabulary up to size 70 and its capitalization.
  Tatoeba Mandarin sentences (CC BY 2.0 FR): short runs of words common in
      conversation, such as 好的, which no word list has.
  FineWeb2 cmn_Hani (ODC-By 1.0, subject to the Common Crawl Terms of Use):
      two-word phrases such as 的同时 that a unigram dictionary types wrong for
      their reading, counted and reviewed into rime_collocations_web.txt.
  amzxyz/rime_wanxiang (CC BY 4.0): supplementary characters beyond the 8105
      standard table (dicts/zi.dict.yaml, filtered to Simplified via OpenCC
      t2s and to what iOS fonts draw, Scripts/ios_han_glyphs.txt) and domain
      vocabularies (diming, mingren, yiren).
  Scripts/rime_words.txt (collected for Vime): newer words, names and terms
      the sources above lack or rank too low, such as 原神 and 避坑.
  Bangumi wiki dump (CC BY-SA 3.0) via Scripts/rime_bangumi.txt: Chinese
      names of anime, games, books and their characters, ranked by how many
      users collected them.

The generated dictionaries contain CC BY-SA 4.0 data (CC-CEDICT, wordfreq) and
CC BY-SA 3.0 data (Bangumi), which 3.0 lets an adaptation carry under 4.0, and
are distributed under CC BY-SA 4.0; see Shared/Resources/ThirdPartyNotices.txt.

Weights. Rime ranks the candidates of one reading by weight and builds a
sentence by maximizing the sum of log(weight) - log(1e8) - 13.8 over its
words. The weight of a word with frequency f (per 1e8 words) is
f^A * exp(B), chosen so that this sum is A times a unigram model's log
probability with a small bonus for fewer words (PHRASE_BONUS). A common pair
of characters then beats a rare word with the same reading, and the most
common character still stays below the weight 1e8 that learned words reach.
"""
import argparse
import bz2
import gzip
import hashlib
import io
import math
import re
import sys
import unicodedata
import urllib.request
import zipfile
from collections import defaultdict
from datetime import date
from pathlib import Path

GITHUB = "https://raw.githubusercontent.com"
SOURCES = {
    "pinyin-data": ("mozillazg/pinyin-data", "fe29ad32bdf352b31a02b9936e537f575432e9a6", "2026-11-01", "MIT"),
    "phrase-pinyin-data": ("mozillazg/phrase-pinyin-data", "4afa3226ce53c9138b939e83c3bb294dbe0da511", "2026-11-01",
                           "MIT; cc_cedict.txt CC BY-SA 4.0"),
    "essay": ("rime/rime-essay-simp", "dc06d4c96ae72ad46b29e3aa824a5d1e8f721fd0", "2022-01-14", "LGPL-3.0"),
    "wordfreq": ("rspeer/wordfreq", "912caf64b657478d1dff1138efdc078947d54bb1", "2025-01-04", "data CC BY-SA 4.0"),
    "wordlist": ("en-wl/wordlist", "1e5b7d3a72f47a71da5d28686c1dd4b397178485", "2026-06-24", "MIT-like"),
    "wanxiang": ("amzxyz/rime_wanxiang", "54de9584b584b8965963a16d948923f322f95c69", "2026-11-23", "CC BY 4.0"),
}
FILES = {
    "tghz": ("pinyin-data", "kTGHZ2013.txt"),
    "mandarin": ("pinyin-data", "kMandarin_8105.txt"),
    "phrases": ("phrase-pinyin-data", "pinyin.txt"),
    "cedict": ("phrase-pinyin-data", "cc_cedict.txt"),
    "essay": ("essay", "essay-zh-hans.txt"),
    "wordfreq_en": ("wordfreq", "wordfreq/data/large_en.msgpack.gz"),
    "scowl": ("wordlist", "data/scowl-pre.txt"),
    "wanxiang_zi": ("wanxiang", "dicts/zi.dict.yaml"),
    "wanxiang_diming": ("wanxiang", "dicts/diming.dict.yaml"),
    "wanxiang_mingren": ("wanxiang", "dicts/mingren.dict.yaml"),
    "wanxiang_yiren": ("wanxiang", "dicts/yiren.dict.yaml"),
}
FILE_SHA256 = {
    "wanxiang_zi": "f321215a3aa7eef6317ec3b9e9725bf777480627488f5b6a42febaf7687e4924",
    "wanxiang_diming": "36ce6276336851eb258f42b52787eb6e826e7052d4b917921960dcb47fa49545",
    "wanxiang_mingren": "02baa1530da465f9723b02476c96c527c926067a5a94264ab81413f571294b32",
    "wanxiang_yiren": "ab041efdaf32af2f799c545244c8575cc5d871eccf6f0317a9a1c6182e61ea98",
}
OPENCC_ST_CHARS = Path(__file__).resolve().parent.parent / "Packages/VimeEngine/Dependencies/VimeRime/OpenCC/STCharacters.txt"
# Tatoeba replaces its export every week and keeps no old ones, so the counts
# taken from it are kept in COLLOCATIONS, which records the export it counted.
# --refresh-tatoeba downloads the current export and counts again.
TATOEBA = ("https://downloads.tatoeba.org/exports/per_language/cmn/cmn_sentences.tsv.bz2", "CC BY 2.0 FR")
COLLOCATIONS = Path(__file__).resolve().parent / "rime_collocations.txt"
# Two-word phrases from FineWeb2 that the dictionary alone would type wrong for
# their reading, with their frequency; the file says how they were chosen.
WEB_COLLOCATIONS = Path(__file__).resolve().parent / "rime_collocations_web.txt"
FINEWEB = ("https://huggingface.co/datasets/HuggingFaceFW/fineweb-2", "ODC-By 1.0")
# Spam from Tencent's web text (porn and gambling site names and the like),
# reviewed by hand; these words drop to the lowest word frequency. The
# reviewed list itself (DOWNWEIGHTS, one word per line, a tab and the
# category) stays out of the repository; only salted hashes of its words are
# committed (DOWNWEIGHT_HASHES), which is all the build needs to match them.
# After editing the list, run --hash-downweights.
WORDS = Path(__file__).resolve().parent / "rime_words.txt"
BANGUMI = Path(__file__).resolve().parent / "rime_bangumi.txt"
IOS_HAN_GLYPHS = Path(__file__).resolve().parent / "ios_han_glyphs.txt"
DOWNWEIGHTS = Path(__file__).resolve().parent / "rime_downweights.txt"
DOWNWEIGHT_HASHES = Path(__file__).resolve().parent / "rime_downweights.sha256"
SOFT_DOWNWEIGHTS = Path(__file__).resolve().parent / "rime_soft_downweights.txt"
SOFT_DOWNWEIGHT_HASHES = Path(__file__).resolve().parent / "rime_soft_downweights.sha256"
DOWNWEIGHT_SALT = "vime-rime-downweight:"
TENCENT = ("https://huggingface.co/conanyu/tencent-ailab-embedding-zh-d200-v0.2.0-optim/resolve/"
           "26b432a69cca98e291a76b6e8e8890f3527b67b5/tencent-ailab-embedding-zh-d200-v0.2.0-key.txt",
           "v0.2.0 vocabulary", "9f4de2a6fcdd79692f172b6cf65078ced619919fd60e80c031f61bf13ac5e58a", "CC BY 3.0")
CHANGYONG = ("https://gist.githubusercontent.com/indiejoseph/eae09c673460aa0b56db/raw/"
             "b3a10af0119b28514cfc694485a317b272f3ab1a/%E7%8E%B0%E4%BB%A3%E6%B1%89%E8%AF%AD%E5%B8%B8%E7%94%A8%E8%AF%8D%E8%A1%A8.txt",
             "gist revision ac66c1900b048e3c72a4388b2304893ca3b9a571",
             "8e16b3e1c40593bfa81e18f285ecc830a349629877d45bdd033c2dd5b77783cb", "no license stated")
UNIHAN = ("https://www.unicode.org/Public/18.0.0/ucd/Unihan.zip", "Unicode 18.0.0",
          "4c93ea9c1f636451729a840978f1667a53886af37ba854fdcce109721c63d43e", "Unicode License V3")

# Weight model (see the module docstring).
PHRASE_BONUS = 2.0
A = 2.5
B = 32.236 - A * (math.log(1e8) + PHRASE_BONUS)
# Share of a character's occurrences inside words counted toward its own weight,
# so a bound character such as 们 still ranks for its syllable.
IN_WORD_SHARE = 0.02
# Frequencies (per 1e8 words) for entries no corpus counts.
FLOOR_WORD = 0.3
FLOOR_CHAR = 0.05
# The frequency of the most common character (的): its weight stays below the
# 1e8 that learned words reach.
TOP_FREQUENCY = 2.8e6
# Each source's share in the logarithm of a frequency several give. Tencent's
# web text is closest to what people type; essay is curated; the 2008 list
# comes from a balanced but more formal corpus.
SOURCE_SHARES = {"tencent": 0.5, "essay": 0.35, "changyong": 0.15}
# Tencent words beyond this rank (among Chinese entries) are left out unless
# another source lists them, as are longer ones.
TENCENT_LIMIT = 400_000
TENCENT_LENGTH = 6
MAX_WORD_LENGTH = 10
# A word no phrase list reads takes its characters' readings only where one
# reading has this share of the character's use.
DOMINANT_READING = 0.9
# Share of a character's standalone use given to a 现代汉语词典 reading the
# standard table lacks: typing it finds the character without outranking the
# standard reading or the characters that own that syllable.
SUPPLEMENT_SHARE = 0.05
# Tatoeba runs of words: at most this many characters, seen this often, with
# this share of their frequency in the sentences.
COLLOCATION_LENGTH = 4
COLLOCATION_MIN_COUNT = 2
COLLOCATION_SHARE = 0.3
# The least frequency (per 1e8 words) of a word in WORDS: about that of a
# fairly common two-character word, so it ranks for its full pinyin without
# outweighing everyday words that share the reading.
NEW_WORD_FREQUENCY = 180
# A word in WORDS marked "yield" stays at most at this share of the most
# frequent other word with its reading (逸语道破 behind 一语道破).
YIELD_SHARE = 0.5
# Bangumi names rank low, above rime-essay-simp's rarest words (0.36) and
# rising with how many users collected them: about 1 at 10, 2.5 at 100 and
# 16 at 10,000. Two-character names, which collide with common words most,
# need BANGUMI_TWO_CHARACTERS collects.
BANGUMI_BASE = 0.4
BANGUMI_EXPONENT = 0.4
BANGUMI_TOP = 30.0
BANGUMI_TWO_CHARACTERS = 50
# Placeholder weights and per-source toggles for Wanxiang supplementary characters
# and domain vocabularies (to be tuned empirically).
# Supplementary characters stay strictly below FLOOR_CHAR (0.05) so they never
# displace any character in the 8105 standard table.
WANXIANG_CHAR_FREQ_MIN = 0.015
WANXIANG_CHAR_FREQ_MAX = 0.045
WANXIANG_DIMING_ENABLED = True
WANXIANG_MINGREN_ENABLED = True
WANXIANG_YIREN_ENABLED = True
WANXIANG_DIMING_FREQ_RANGE = (0.35, 3.0)
WANXIANG_MINGREN_FREQ_RANGE = (0.35, 3.0)
WANXIANG_YIREN_FREQ_RANGE = (0.35, 3.0)
# Readings the character table leaves out: colloquial ones, interjections
# (嗯 is read ng there, which the speller drops for abbreviations), and the
# only characters of syllables no listed character has. Each is a share of
# the character's standalone use; a character the table lacks is added.
EXTRA_READINGS = {
    ("这", "zhei"): 0.05, ("那", "nei"): 0.03, ("哪", "nei"): 0.03,
    ("嗯", "en"): 1.0, ("诶", "ei"): 1.0, ("欸", "ei"): 0.3,
    ("忒", "tei"): 0.1, ("忒", "te"): 0.3, ("欻", "chua"): 0.3, ("挼", "rua"): 1.0,
    ("覅", "fiao"): 1.0, ("鞥", "eng"): 1.0, ("黁", "nun"): 1.0, ("𰻞", "biang"): 1.0,
}

ENGLISH_SIZE = 70
ENGLISH_LIMIT = 60000
# Short words that rank above Chinese abbreviations; other two-letter words
# would bury abbreviations such as "my" for 没有.
ENGLISH_SHORT_TOP = {"ok", "hi", "wifi", "qq"}
# Capitalization the word list lacks or does not prefer, and brand names.
ENGLISH_CASING = [
    "OK", "iPhone", "iPad", "iPod", "iOS", "iPadOS", "macOS", "watchOS", "tvOS", "visionOS", "iCloud", "iMessage",
    "iTunes", "AirPods", "AirDrop", "MacBook", "iMac", "FaceTime", "CarPlay", "Siri", "Xcode", "GitHub", "GitLab",
    "YouTube", "Google", "Gmail", "Facebook", "Instagram", "WhatsApp", "WeChat", "TikTok", "LinkedIn", "PayPal",
    "Netflix", "Spotify", "Twitter", "Reddit", "Wikipedia", "Microsoft", "Windows", "Android", "Bluetooth",
    "USB", "PDF", "PPT", "Excel", "PowerPoint", "JavaScript", "TypeScript", "Python", "Java", "Swift",
    "Kotlin", "Linux", "Ubuntu", "ChatGPT", "OpenAI", "Tesla", "Nike", "Adidas", "Starbucks", "McDonald's", "KFC",
    "Uber", "Airbnb", "Amazon", "Apple", "Samsung", "Huawei", "Xiaomi", "Sony", "Nintendo", "PlayStation", "Xbox",
    "Steam", "Zoom", "Slack", "Discord", "Telegram", "Photoshop", "Chrome", "Safari", "Firefox", "HTML", "CSS",
    "API", "AI", "App", "DIY", "VIP", "CEO", "PS", "TV", "PC", "ID", "DJ", "UI", "UX", "FAQ", "GPS", "SUV",
    # Common in Chinese chat, or cased wrong by the word list.
    "QQ", "RAM", "ROM", "HP", "HR", "PR", "PM", "MV", "AR", "VR", "Dell", "Intel", "Mac",
    "OPPO", "vivo", "OnePlus", "Lenovo", "ThinkPad", "ASUS", "ROG", "HarmonyOS", "MIUI", "HyperOS", "ColorOS",
    "App Store", "Apple Pay", "Apple Watch", "Face ID", "Touch ID", "HomePod", "SSD", "HDR", "OLED", "Type-C",
    "RTX", "GTX", "KPI", "OKR", "DDL", "GPT", "DeepSeek", "Kimi", "Midjourney", "VS Code", "Redis",
    "DOTA", "CSGO", "PUBG", "MBTI", "INTJ", "INTP", "ENTJ", "ENTP", "INFJ", "INFP", "ENFJ", "ENFP",
    "ISTJ", "ISFJ", "ESTJ", "ESFJ", "ISTP", "ISFP", "ESTP", "ESFP", "vlog", "OOC", "coser", "KTV", "K-pop",
    "emm", "hhh", "okk", "APK", "CBA", "FIFA", "Tencent", "Alibaba", "ByteDance", "BYD", "NIO",
]
# Spellings that give more than one form, the first preferred.
ENGLISH_FORMS = {"wifi": ["WiFi", "Wi-Fi"]}
# Frequency per 1e8 words at least for listed words: the word list has many
# of them rarely or not at all, which would leave them out.
ENGLISH_LISTED_FREQUENCY = 100

VARIANT_INFO = re.compile(r"^(\+|([ABZCD_][.=?v~V\-@x]?(\{\d+\})?\s*)+)$")


def cached(url, cache):
    return cache / re.sub(r"[^A-Za-z0-9._-]", "_", url.split("://", 1)[1])


def fetch(url, cache, sha256=None):
    target = cached(url, cache)
    if not target.exists():
        print(f"fetching {url}", file=sys.stderr)
        request = urllib.request.Request(url, headers={"User-Agent": "Vime-rime-builder"})
        with urllib.request.urlopen(request, timeout=120) as response:
            data = response.read()
        cache.mkdir(parents=True, exist_ok=True)
        # Renamed into place whole: a run cut short must not leave a truncated
        # file that later offline runs take for the source.
        partial = target.with_name(target.name + ".partial")
        partial.write_bytes(data)
        partial.replace(target)
    data = target.read_bytes()
    if sha256 and hashlib.sha256(data).hexdigest() != sha256:
        print(f"warning: {url} differs from the pinned file (sha256 {sha256}); "
              f"the dictionaries will differ from the shipped ones", file=sys.stderr)
    return data


def source(key, cache):
    name, path = FILES[key]
    repo, commit = SOURCES[name][:2]
    return fetch(f"{GITHUB}/{repo}/{commit}/{path}", cache, FILE_SHA256.get(key))


def lines(data):
    for line in data.decode("utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            yield line


def unpack_msgpack(data):
    """Decodes the msgpack subset wordfreq uses (maps, arrays, strings, ints)."""
    position = 0

    def take(n):
        nonlocal position
        chunk = data[position:position + n]
        position += n
        return chunk

    def number(n):
        return int.from_bytes(take(n), "big")

    def value():
        kind = take(1)[0]
        if kind <= 0x7F:
            return kind
        if 0x80 <= kind <= 0x8F:
            return {value(): value() for _ in range(kind & 0x0F)}
        if 0x90 <= kind <= 0x9F:
            return [value() for _ in range(kind & 0x0F)]
        if 0xA0 <= kind <= 0xBF:
            return take(kind & 0x1F).decode("utf-8")
        sizes = {0xCC: 1, 0xCD: 2, 0xCE: 4, 0xCF: 8}
        if kind in sizes:
            return number(sizes[kind])
        strings = {0xD9: 1, 0xDA: 2, 0xDB: 4}
        if kind in strings:
            return take(number(strings[kind])).decode("utf-8")
        arrays = {0xDC: 2, 0xDD: 4}
        if kind in arrays:
            return [value() for _ in range(number(arrays[kind]))]
        maps = {0xDE: 2, 0xDF: 4}
        if kind in maps:
            return {value(): value() for _ in range(number(maps[kind]))}
        if kind == 0xC0:
            return None
        if kind in (0xC2, 0xC3):
            return kind == 0xC3
        raise ValueError(f"unsupported msgpack type {kind:#x}")

    return value()


def wordfreq_table(data):
    """Word -> frequency per 1e8 words from a wordfreq cBpack file."""
    bins = unpack_msgpack(gzip.decompress(data))
    assert bins[0].get("format") == "cB", bins[0]
    return {word: 10 ** (-index / 100) * 1e8 for index, words in enumerate(bins) if index for word in words}


def syllable(text):
    """Toned pinyin -> Rime spelling (no tone, ü as v), or None."""
    result = []
    for ch in unicodedata.normalize("NFD", text.strip().lower()):
        if ch == "̈":
            if result and result[-1] == "u":
                result[-1] = "v"
        elif not unicodedata.combining(ch):
            result.append(ch)
    text = "".join(result)
    return text if text.isascii() and text.isalpha() else None


def load_characters(cache):
    readings = {}
    for line in lines(source("tghz", cache)):
        code, values = line.split(":", 1)
        char = chr(int(code[2:], 16))
        spelled = [syllable(v) for v in values.split(",")]
        readings[char] = list(dict.fromkeys(s for s in spelled if s))
    primary = {}
    for line in lines(source("mandarin", cache)):
        code, value = line.split(":", 1)
        spelled = syllable(value.split(",")[0])
        if spelled:
            primary[chr(int(code[2:], 16))] = spelled
    pinlu = defaultdict(dict)
    supplement = {}
    archive = zipfile.ZipFile(io.BytesIO(fetch(UNIHAN[0], cache, UNIHAN[2])))
    for line in archive.read("Unihan_Readings.txt").decode("utf-8").splitlines():
        if "\tkXHC1983\t" in line:
            code, _, values = line.split("\t")
            char = chr(int(code[2:], 16))
            if char in readings:
                spelled = [syllable(v) for v in re.findall(r":(\S+)", values)]
                extra = [s for s in dict.fromkeys(spelled) if s and s not in readings[char]]
                if extra:
                    supplement[char] = extra
            continue
        if "\tkHanyuPinlu\t" not in line:
            continue
        code, _, values = line.split("\t")
        for match in re.finditer(r"(\S+)\((\d+)\)", values):
            spelled = syllable(match.group(1))
            if spelled:
                counts = pinlu[chr(int(code[2:], 16))]
                counts[spelled] = counts.get(spelled, 0) + int(match.group(2))
    return readings, primary, pinlu, supplement


def load_phrases(key, cache, charset, valid):
    phrases = defaultdict(list)
    for line in lines(source(key, cache)):
        if ":" not in line:
            continue
        word, values = line.split(":", 1)
        word = word.strip()
        spelled = [syllable(v) for v in values.split()]
        if (len(word) < 2 or len(word) != len(spelled) or any(c not in charset for c in word)
                or any(s not in valid for s in spelled)):
            continue
        reading = " ".join(spelled)
        if reading not in phrases[word]:
            phrases[word].append(reading)
    return phrases


def load_essay(cache):
    """Word -> frequency from essay's counts, scaled so the most common entry
    has TOP_FREQUENCY."""
    counts = {}
    for line in lines(source("essay", cache)):
        parts = line.split("\t")
        if len(parts) == 2 and parts[1].isdigit():
            counts[parts[0]] = counts.get(parts[0], 0) + int(parts[1])
    top = max(counts.values())
    return {word: count * TOP_FREQUENCY / top for word, count in counts.items()}


def load_tencent(cache, charset):
    """Chinese words in Tencent's frequency order."""
    words, seen = [], set()
    for raw in fetch(TENCENT[0], cache, TENCENT[2]).split(b"\n"):
        word = raw.decode("gb18030", "replace").strip()
        if word and word not in seen and all(c in charset for c in word):
            seen.add(word)
            words.append(word)
    return words


def numbered_syllable(text):
    """Pinyin with a tone number (lv4, nue4, Zhong1) -> Rime spelling."""
    text = re.sub(r"[0-9]", "", text.strip().lower()).replace("u:", "v")
    return re.sub(r"^([nl])ue$", r"\1ve", text) or None


def load_changyong(cache, charset, valid):
    """Word -> (readings, frequency rank) from 现代汉语常用词表."""
    table = {}
    for line in fetch(CHANGYONG[0], cache, CHANGYONG[2]).decode("utf-8").splitlines():
        parts = line.strip().split("\t")
        if len(parts) != 3 or not parts[2].isdigit() or any(c not in charset for c in parts[0]):
            continue
        word, spelled = parts[0], [numbered_syllable(v) for v in parts[1].split("'")]
        readings, rank = table.get(word, ([], int(parts[2])))
        if len(spelled) == len(word) and all(v in valid for v in spelled):
            reading = " ".join(spelled)
            if reading not in readings:
                readings.append(reading)
        table[word] = (readings, min(rank, int(parts[2])))
    return table


def load_opencc_t2s():
    """Builds a Traditional -> Simplified character map by inverting OpenCC's STCharacters.txt."""
    t2s = defaultdict(set)
    for line in OPENCC_ST_CHARS.read_text(encoding="utf-8").splitlines():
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


def parse_wanxiang_dict(data, valid):
    """Parses a Wanxiang Rime yaml dict (word\\ttoned_pinyin\\tweight), converting toned
    pinyin to Vime's toneless syllables and dropping entries with unsupported syllables."""
    in_body = False
    rows = []
    dropped_syllable = 0
    for raw in data.decode("utf-8").splitlines():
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
        spelled = [syllable(token) for token in raw_pinyin.split()]
        if not text or len(spelled) != len(text) or any(s not in valid for s in spelled):
            dropped_syllable += 1
            continue
        rows.append((text, " ".join(spelled), raw_weight))
    return rows, dropped_syllable


def map_wanxiang_weight(raw_weight, max_weight, freq_min, freq_max):
    """Monotonically maps a Wanxiang integer weight into [freq_min, freq_max]."""
    if raw_weight <= 1 or max_weight <= 1:
        return freq_min
    ratio = math.log(raw_weight) / math.log(max_weight)
    return freq_min + (freq_max - freq_min) * max(0.0, min(1.0, ratio))


def ios_han_glyphs():
    """The Han code points iOS fonts draw, from Scripts/ios_han_glyphs.txt."""
    drawn = set()
    for line in IOS_HAN_GLYPHS.read_text().splitlines():
        if line and not line.startswith("#"):
            first, last = line.split("-")
            drawn.update(range(int(first, 16), int(last, 16) + 1))
    return drawn


def load_wanxiang_chars(cache, base_charset, valid, t2s):
    """Loads supplementary Simplified characters from Wanxiang zi.dict.yaml.
    - Existing characters in `base_charset` are untouched.
    - Traditional variants whose t2s(c) != c and simplified form exists in `base_charset`
      (or in Wanxiang itself) are dropped.
    - Characters no iOS font draws (Scripts/ios_han_glyphs.txt) are dropped."""
    rows, dropped_syllable = parse_wanxiang_dict(source("wanxiang_zi", cache), valid)
    single_rows = [(ch, code, w) for ch, code, w in rows if len(ch) == 1]
    wanxiang_chars = {ch for ch, _, _ in single_rows}
    known_simplified = base_charset | wanxiang_chars

    drawn = ios_han_glyphs()
    kept = {}
    dropped_traditional = dropped_undrawn = 0
    for ch, code, w in single_rows:
        if ch in base_charset:
            continue
        if ord(ch) not in drawn:
            dropped_undrawn += 1
            continue
        simps = t2s.get(ch)
        if simps and any(s in known_simplified for s in simps):
            dropped_traditional += 1
            continue
        prev = kept.get((ch, code))
        if prev is None or w > prev:
            kept[ch, code] = w

    max_w = max(kept.values(), default=1)
    mapped = {
        (ch, code): map_wanxiang_weight(w, max_w, WANXIANG_CHAR_FREQ_MIN, WANXIANG_CHAR_FREQ_MAX)
        for (ch, code), w in kept.items()
    }
    print(f"wanxiang zi: +{len(mapped)} readings ({len({c for c, _ in mapped})} chars), "
          f"dropped {dropped_syllable} invalid-syllable, {dropped_traditional} traditional variants, "
          f"{dropped_undrawn} iOS cannot draw",
          file=sys.stderr)
    return mapped


def load_wanxiang_domain_words(key, cache, existing_words, full_charset, valid, downweighted, freq_range):
    """Loads supplementary domain words (diming/mingren/yiren) not already in `existing_words`."""
    rows, dropped_syllable = parse_wanxiang_dict(source(key, cache), valid)
    best_by_pair = {}
    for text, code, w in rows:
        if len(text) < 2 or len(text) > MAX_WORD_LENGTH:
            continue
        if text in existing_words or downweight_hash(text) in downweighted:
            continue
        if any(c not in full_charset for c in text):
            continue
        prev = best_by_pair.get((text, code))
        if prev is None or w > prev:
            best_by_pair[text, code] = w

    max_w = max(best_by_pair.values(), default=1)
    freq_min, freq_max = freq_range
    mapped = {
        (text, code): map_wanxiang_weight(w, max_w, freq_min, freq_max)
        for (text, code), w in best_by_pair.items()
    }
    print(f"{key}: +{len(mapped)} entries ({len({t for t, _ in mapped})} words), "
          f"dropped {dropped_syllable} invalid-syllable", file=sys.stderr)
    return mapped


def rank_scale(ranked, reference):
    """Maps a frequency rank to the frequency of the word with that rank in
    `reference` (word -> frequency), so ranked lists share essay's scale.
    Ranks past the reference follow Zipf's law from its last word."""
    values = sorted(reference.values(), reverse=True)
    last = len(values)
    return {word: values[rank] if rank < last else values[-1] * last / (rank + 1)
            for rank, word in enumerate(ranked)}


def weight(frequency):
    return math.exp(A * math.log(frequency) + B)


def build_chinese(cache, refresh_tatoeba=False):
    readings, primary, pinlu, supplement = load_characters(cache)
    charset = set(readings)
    for char, spelled in EXTRA_READINGS:
        readings.setdefault(char, []).append(spelled)
    valid = {s for values in readings.values() for s in values} - {"m", "n", "ng", "hm", "hng"}
    for char in list(readings):
        readings[char] = [s for s in readings[char] if s in valid]
        if not readings[char]:
            del readings[char]  # only m, n or ng
    # Supplementary readings join only the character entries below; phrase
    # readings and the weight split keep to the standard readings.
    standard = {char: list(values) for char, values in readings.items()}
    phrases = load_phrases("phrases", cache, charset, valid)
    cedict = load_phrases("cedict", cache, charset, valid)
    essay = load_essay(cache)
    tencent_order = load_tencent(cache, charset)
    changyong = load_changyong(cache, charset, valid)
    # Characters and words each follow their own order in the ranked lists.
    sources = {"essay": essay}
    for name, ranked in (("tencent", tencent_order),
                         ("changyong", sorted(changyong, key=lambda w: changyong[w][1]))):
        scaled = {}
        for single in (True, False):
            subset = [w for w in ranked if (len(w) == 1) == single]
            reference = {w: f for w, f in essay.items() if (len(w) == 1) == single}
            scaled.update(rank_scale(subset, reference))
        sources[name] = scaled
    tencent_rank = {}
    for word in tencent_order:
        if len(word) > 1:
            tencent_rank[word] = len(tencent_rank)

    def frequency(word):
        found = {name: table[word] for name, table in sources.items() if word in table}
        if not found:
            return None
        total = sum(SOURCE_SHARES[name] for name in found)
        return math.exp(sum(SOURCE_SHARES[name] * math.log(f) for name, f in found.items()) / total)

    def share(char):
        """Reading -> share of the character's standalone use."""
        values = standard[char]
        counts = pinlu.get(char)
        if counts and any(counts.get(s) for s in values):
            total = sum(counts.get(s, 0) for s in values) + len(values)
            return {s: (counts.get(s, 0) + 1) / total for s in values}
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
        """Readings of the longest listed words inside `word`, and of
        characters with one dominant reading in between; None when a
        character's reading stays open."""
        parts, start = [], 0
        while start < len(word):
            for end in range(min(len(word), start + MAX_WORD_LENGTH), start + 1, -1):
                found = known_readings(word[start:end])
                if found:
                    parts.append(found[0])
                    start = end
                    break
            else:
                if word[start] not in dominant:
                    return None
                parts.append(dominant[word[start]])
                start += 1
        return " ".join(parts)

    # Words: every word a frequency source lists, with readings from the
    # phrase lists, else inferred from its parts.
    downweighted = downweight_hashes()
    soft_downweighted = soft_downweight_hashes()
    words = {}
    candidates = {w for w in essay if len(w) > 1} | {w for w in changyong if len(w) > 1}
    # Two-character words only Tencent has are mostly names, typos and
    # fragments (泥嚎, 我门); a phrase list must know them too.
    candidates |= {w for w, rank in tencent_rank.items() if rank < TENCENT_LIMIT and len(w) <= TENCENT_LENGTH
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
        h = downweight_hash(word)
        if h in downweighted:
            f = FLOOR_WORD
        elif h in soft_downweighted:
            f = max(FLOOR_WORD, f * soft_downweighted[h])
        words[word] = (spellings, f)

    # Characters: standalone frequency plus a share of their use in words,
    # split between readings.
    in_word = defaultdict(lambda: defaultdict(float))
    for word, (spellings, f) in words.items():
        for spelled in spellings:
            for char, s in zip(word, spelled.split()):
                in_word[char][s] += f / len(spellings)
    entries = {}
    for char, values in readings.items():
        standalone = frequency(char) or FLOOR_CHAR
        shares = share(char)
        for s in values:
            f = standalone * shares[s] + IN_WORD_SHARE * in_word[char].get(s, 0.0)
            if (char, s) in EXTRA_READINGS:
                f = standalone * EXTRA_READINGS[char, s]
            entries[char, s] = max(f, FLOOR_CHAR)
        for s in supplement.get(char, []):
            if s in valid and (char, s) not in entries:
                entries[char, s] = max(standalone * SUPPLEMENT_SHARE + IN_WORD_SHARE * in_word[char].get(s, 0.0),
                                       FLOOR_CHAR)

    # Collocations from Tatoeba and the web; one that is a listed word keeps its reading.
    unigram = {word: f for word, (_, f) in words.items()}
    unigram.update({char: frequency(char) or FLOOR_CHAR for char in readings})
    counted = {word for word, (_, f) in words.items() if f > FLOOR_WORD}
    if refresh_tatoeba:
        count_collocations(cache, charset, unigram, counted)
    phrases = collocations()
    for gram, f in web_collocations().items():
        phrases[gram] = max(f, phrases.get(gram, 0.0))
    for gram, f in phrases.items():
        text = "".join(gram)
        if text in words:
            words[text] = (words[text][0], max(f, words[text][1]))
        else:
            # Parts the vocabulary no longer lists are read like any word; a
            # character with no reading of its own leaves the phrase out.
            parts = [words[w][0][0] if w in words else best.get(w) if len(w) == 1 else inferred_reading(w)
                     for w in gram]
            if all(parts):
                words[text] = ([" ".join(parts)], f)
    # Bangumi names the sources lack, read like any other word; a name with a
    # character outside 通用规范汉字表 (traditional or Japanese forms) is left out.
    # Transliterated names often read a character its usual way where a word
    # inside would not (莉莉什卡 is li li shi ka, not 什 shen as in 什卡), so a
    # name whose characters all have one dominant reading lists that too.
    for word, collects in bangumi_names():
        if word in words or len(word) > MAX_WORD_LENGTH or not all(c in charset for c in word):
            continue
        if (len(word) == 2 and collects < BANGUMI_TWO_CHARACTERS) or downweight_hash(word) in downweighted:
            continue
        spellings = list(known_readings(word) or [])
        if not spellings:
            spellings = [reading] if (reading := inferred_reading(word)) else []
            if all(c in dominant for c in word):
                plain = " ".join(dominant[c] for c in word)
                if plain not in spellings:
                    spellings.append(plain)
        if spellings:
            words[word] = (spellings, min(BANGUMI_TOP, BANGUMI_BASE * (1 + collects) ** BANGUMI_EXPONENT) * len(spellings))
    # Newer words the sources lack; a listed word they have keeps its
    # readings and ranks at least as high.
    listed = listed_words(valid)
    yielding = {word for word, _, yields in listed if yields}
    for word, spelled, yields in listed:
        spellings, f = words.get(word, ([], 0.0))
        if spelled not in spellings:
            spellings = spellings + [spelled]
        words[word] = (spellings, f if yields else max(f, NEW_WORD_FREQUENCY * len(spellings)))
    for word, (spellings, f) in words.items():
        for spelled in spellings:
            entries[word, spelled] = f / len(spellings)

    # Wanxiang supplementary Simplified characters (outside the existing character table).
    t2s = load_opencc_t2s()
    existing_chars = set(readings)
    extra_chars = load_wanxiang_chars(cache, existing_chars, valid, t2s)
    for (ch, code), f in extra_chars.items():
        entries.setdefault((ch, code), f)
    full_charset = existing_chars | {ch for ch, _ in extra_chars}

    # Wanxiang domain vocabularies (diming, mingren, yiren); existing words stay untouched.
    existing_words = set(words)
    domain_specs = [
        ("wanxiang_diming", WANXIANG_DIMING_ENABLED, WANXIANG_DIMING_FREQ_RANGE),
        ("wanxiang_mingren", WANXIANG_MINGREN_ENABLED, WANXIANG_MINGREN_FREQ_RANGE),
        ("wanxiang_yiren", WANXIANG_YIREN_ENABLED, WANXIANG_YIREN_FREQ_RANGE),
    ]
    for key, enabled, freq_range in domain_specs:
        if not enabled:
            continue
        domain_entries = load_wanxiang_domain_words(
            key, cache, existing_words, full_charset, valid, downweighted, freq_range)
        for (text, code), f in domain_entries.items():
            entries[text, code] = f
            existing_words.add(text)

    # Words marked "yield", once every word they could outrank is in.
    rivals = defaultdict(float)
    for (text, code), f in entries.items():
        if len(text) > 1 and text not in yielding:
            rivals[code] = max(rivals[code], f)
    for word, spelled, yields in listed:
        if yields:
            limit = min(NEW_WORD_FREQUENCY, rivals[spelled] * YIELD_SHARE) or NEW_WORD_FREQUENCY
            entries[word, spelled] = max(entries[word, spelled], limit)

    entries = [(text, code, f) for (text, code), f in entries.items()]
    entries.sort(key=lambda e: (-e[2], e[1], e[0]))
    return entries, valid


def segment(text, unigram):
    """The most likely words of `text` under the unigram model."""
    best = [(0.0, 0)] + [None] * len(text)
    for end in range(1, len(text) + 1):
        for start in range(max(0, end - MAX_WORD_LENGTH), end):
            word = text[start:end]
            if best[start] is None or (word not in unigram and end - start > 1):
                continue
            cost = best[start][0] + PHRASE_BONUS - math.log(unigram.get(word, FLOOR_CHAR) / 1e8)
            if best[end] is None or cost < best[end][0]:
                best[end] = (cost, start)
    words, end = [], len(text)
    while end:
        start = best[end][1]
        words.append(text[start:end])
        end = start
    return words[::-1]


def count_collocations(cache, charset, unigram, counted):
    """Counts short runs of words in Tatoeba's conversational sentences, such as
    好的 or 走吧, which no word list has but people type as a unit, and writes
    them to COLLOCATIONS. Without them a unigram model prefers a rare word with
    the same reading (号的)."""
    counts = defaultdict(int)
    total = 0
    raw = fetch(TATOEBA[0], cache)
    data = bz2.decompress(raw).decode("utf-8")
    for line in data.splitlines():
        text = line.split("\t")[-1]
        if any(("\u3400" <= c <= "\u9fff") and c not in charset for c in text):
            continue  # most likely Traditional Chinese
        for run in re.findall("[" + "".join(sorted(charset)) + "]+", text):
            words = segment(run, unigram)
            total += len(words)
            for n in (2, 3):
                for i in range(len(words) - n + 1):
                    gram = tuple(words[i:i + n])
                    if len("".join(gram)) <= COLLOCATION_LENGTH and "".join(gram) not in counted:
                        counts[gram] += 1
    kept = sorted((gram for gram, count in counts.items() if count >= COLLOCATION_MIN_COUNT),
                  key=lambda gram: (-counts[gram], gram))
    with COLLOCATIONS.open("w", encoding="utf-8") as out:
        out.write("# Short runs of words counted in the Tatoeba Mandarin sentences (CC BY 2.0 FR,\n"
                  "# https://tatoeba.org) by Scripts/build_rime_dicts.py --refresh-tatoeba; no sentence\n"
                  "# is included. Each line holds the words of a run and how often it occurs.\n")
        downloaded = date.fromtimestamp(cached(TATOEBA[0], cache).stat().st_mtime).isoformat()
        out.write(f"# source: {TATOEBA[0]} export {downloaded} "
                  f"sha256 {hashlib.sha256(raw).hexdigest()}\n")
        out.write(f"# words: {total}\n")
        for gram in kept:
            out.write(f"{' '.join(gram)}\t{counts[gram]}\n")


def collocation_source():
    """The `source:` line of COLLOCATIONS: URL, export date and SHA-256."""
    for line in COLLOCATIONS.read_text(encoding="utf-8").splitlines():
        if line.startswith("# source: "):
            return line[len("# source: "):]
    raise SystemExit(f"{COLLOCATIONS} has no source line")


def collocations():
    """Run of words -> frequency per 1e8 words, from COLLOCATIONS."""
    total, counts = None, {}
    for line in COLLOCATIONS.read_text(encoding="utf-8").splitlines():
        if line.startswith("# words: "):
            total = int(line[len("# words: "):])
        elif line and not line.startswith("#"):
            gram, count = line.split("\t")
            counts[tuple(gram.split(" "))] = int(count)
    return {gram: count / total * 1e8 * COLLOCATION_SHARE for gram, count in counts.items()}


def web_collocations():
    """Run of words -> frequency per 1e8 words, from WEB_COLLOCATIONS."""
    phrases = {}
    for line in WEB_COLLOCATIONS.read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#"):
            gram, f = line.split("\t")
            phrases[tuple(gram.split(" "))] = float(f)
    return phrases


def bangumi_names():
    """(name, collects) pairs from BANGUMI."""
    pairs = []
    for line in BANGUMI.read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#"):
            name, collects = line.split("\t")
            pairs.append((name, int(collects)))
    return pairs


def listed_words(valid):
    """(word, reading, whether it yields) from WORDS, checked against the syllables."""
    listed = []
    for number, line in enumerate(WORDS.read_text(encoding="utf-8").splitlines(), 1):
        if not line or line.startswith("#"):
            continue
        word, spelled, *mark = line.split("\t")
        if mark not in ([], ["yield"]):
            raise SystemExit(f"{WORDS.name}:{number}: {line!r} has an unknown third column")
        syllables = spelled.split(" ")
        if len(syllables) != len(word) or not all(s in valid for s in syllables):
            raise SystemExit(f"{WORDS.name}:{number}: {line!r} needs one known syllable per character")
        listed.append((word, spelled, bool(mark)))
    return listed


def full_pinyin(code, valid):
    """True when `code` splits into whole pinyin syllables."""
    spellings = valid | {re.sub(r"^([jqxy])u", r"\1v", s) for s in valid} | {re.sub(r"^([nl])ve$", r"\1ue", s) for s in valid}
    reachable = [True] + [False] * len(code)
    for end in range(1, len(code) + 1):
        reachable[end] = any(reachable[start] and code[start:end] in spellings for start in range(max(0, end - 6), end))
    return reachable[-1]


def load_scowl(cache):
    """Code (lowercase letters) -> spellings in the word list up to ENGLISH_SIZE."""
    forms = defaultdict(set)
    for line in source("scowl", cache).decode("utf-8").splitlines():
        line = line.split(" #", 1)[0].strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(": ")
        info = parts[0].split()
        if not info or not info[0].isdigit() or int(info[0]) > ENGLISH_SIZE or "AU" in info:
            continue
        rest = parts[1:]
        if rest and "<" not in rest[0] and VARIANT_INFO.match(rest[0]):
            if set(re.findall(r"[ABZCD_]", rest[0])) == {"D"}:
                continue
            rest = rest[1:]
        if not rest:
            continue
        lemma = rest[0].split(" <", 1)[0].split(" {", 1)[0].split(" (", 1)[0]
        # Inflections may hold marked variants, "(was | @: wast)": rejoin what
        # ": " split so "is" and "been" after one stay, and skip the variants.
        inflections = re.split(r"[,|()]", ": ".join(rest[1:]))
        texts = [lemma] + [t for t in inflections if ": " not in t]
        for text in texts:
            text = text.strip().split(": ")[-1].strip().strip("-@!*~†").strip()
            if not re.fullmatch(r"[A-Za-z][A-Za-z'\-]*[A-Za-z]", text):
                continue
            code = re.sub(r"[^a-z]", "", text.lower())
            if code:
                forms[code].add(text)
    return forms


def preferred_form(code, spellings):
    """The plain lowercase word when the list has it, else its most common shape."""
    plain = [s for s in spellings if re.sub(r"[^a-z]", "", s) == code and s == s.lower() and s.isalpha()]
    if plain:
        return plain[0]
    lower = [s for s in spellings if s == s.lower()]
    if lower:
        return min(lower, key=len)
    return sorted(spellings, key=lambda s: (sum(c.isupper() for c in s), len(s), s))[0]


def build_english(cache, valid):
    frequencies = wordfreq_table(source("wordfreq_en", cache))
    forms = load_scowl(cache)
    casing = {re.sub(r"[^a-z]", "", word.lower()): word for word in ENGLISH_CASING}
    casing.update({code: forms_[0] for code, forms_ in ENGLISH_FORMS.items()})
    by_code = defaultdict(float)
    for word, f in frequencies.items():
        code = re.sub(r"[^a-z]", "", word)
        if code and re.fullmatch(r"[a-z][a-z'\-]*", word):
            by_code[code] += f
    words = []
    for code, f in by_code.items():
        if len(code) < 2 or not (code in forms or code in casing):
            continue
        words.append((code, casing.get(code) or preferred_form(code, forms[code]), f))
    for code, word in casing.items():
        if code not in by_code:
            words.append((code, word, ENGLISH_LISTED_FREQUENCY))
    words = [(code, word, max(f, ENGLISH_LISTED_FREQUENCY) if code in casing else f) for code, word, f in words]
    words.sort(key=lambda w: -w[2])
    words = words[:ENGLISH_LIMIT]
    top = math.log(words[0][2])
    bottom = math.log(min(w[2] for w in words))
    entries = []
    for code, word, f in words:
        rank = (math.log(f) - bottom) / (top - bottom)
        # Quality as Rime compares it across translators: a Chinese sentence
        # is 0 and a Chinese word with the full reading is about 1. A word
        # that is also whole pinyin, or a short one that may be an
        # abbreviation, ranks below Chinese; any other ranks above sentences.
        if full_pinyin(code, valid) or (len(code) < 3 and code not in ENGLISH_SHORT_TOP):
            quality = -0.6 + 0.4 * rank
        else:
            quality = 0.3 + 0.6 * rank
        # With initial_quality -1, a weight of (quality + 1) * 1e8 gives this quality.
        entries.append((word, code, (quality + 1) * 1e8))
        for extra in ENGLISH_FORMS.get(code, [])[1:]:
            entries.append((extra, code, (quality + 0.99) * 1e8))
    entries.sort(key=lambda e: (-e[2], e[1]))
    return entries


def write_dict(path, name, header, entries):
    with path.open("w", encoding="utf-8") as out:
        out.write(header)
        out.write(f"---\nname: {name}\nversion: \"1\"\nsort: by_weight\n...\n")
        for text, code, w in entries:
            out.write(f"{text}\t{code}\t{w:.6g}\n")


def downweight_hash(word):
    """The first 64 bits of the salted SHA-256 of the word, in hex."""
    return hashlib.sha256((DOWNWEIGHT_SALT + word).encode("utf-8")).hexdigest()[:16]


def downweight_hashes():
    return {line for line in DOWNWEIGHT_HASHES.read_text(encoding="utf-8").splitlines()
            if line and not line.startswith("#")}


def soft_downweight_hashes():
    if not SOFT_DOWNWEIGHT_HASHES.exists():
        return {}
    factors = {}
    for line in SOFT_DOWNWEIGHT_HASHES.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        digest, factor = line.split("\t")
        factors[digest] = float(factor)
    return factors


def hash_downweights():
    """Writes DOWNWEIGHT_HASHES (and SOFT_DOWNWEIGHT_HASHES when present) from
    the reviewed lists, sorted so the files keep neither order nor notes."""
    words = {line.split("\t")[0] for line in DOWNWEIGHTS.read_text(encoding="utf-8").splitlines()
             if line and not line.startswith("#")}
    hashes = sorted({downweight_hash(word) for word in words})
    assert len(hashes) == len(words), "hash collision"
    DOWNWEIGHT_HASHES.write_text(
        "# Salted SHA-256 (first 64 bits) of the words build_rime_dicts.py drops to\n"
        "# the lowest frequency: web spam from the Tencent vocabulary, reviewed by\n"
        "# hand. Generated by build_rime_dicts.py --hash-downweights.\n"
        + "".join(h + "\n" for h in hashes), encoding="utf-8")
    print(f"{len(hashes)} downweighted words hashed", file=sys.stderr)
    if SOFT_DOWNWEIGHTS.exists():
        soft = {}
        for line in SOFT_DOWNWEIGHTS.read_text(encoding="utf-8").splitlines():
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            word, factor = parts[0], float(parts[1])
            assert 0.0 < factor < 1.0, f"invalid soft downweight factor for {word}: {factor}"
            digest = downweight_hash(word)
            assert digest not in soft, "hash collision"
            soft[digest] = factor
        SOFT_DOWNWEIGHT_HASHES.write_text(
            "# Salted SHA-256 (first 64 bits) and frequency multiplier for words\n"
            "# softly downweighted so everyday homophones rank first while keeping\n"
            "# these words typeable. Generated by build_rime_dicts.py --hash-downweights.\n"
            + "".join(f"{h}\t{soft[h]:g}\n" for h in sorted(soft)), encoding="utf-8")
        print(f"{len(soft)} soft-downweighted words hashed", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("output", type=Path, nargs="?")
    parser.add_argument("--hash-downweights", action="store_true",
                        help=f"write {DOWNWEIGHT_HASHES.name} from the reviewed {DOWNWEIGHTS.name}, then stop")
    parser.add_argument("--cache", type=Path, default=Path("/private/tmp/vime-rime-sources"))
    parser.add_argument("--refresh-tatoeba", action="store_true",
                        help=f"count the current Tatoeba export again into {COLLOCATIONS.name}")
    args = parser.parse_args()
    if args.hash_downweights:
        hash_downweights()
        return
    if args.output is None:
        parser.error("output is required")
    args.output.mkdir(parents=True, exist_ok=True)
    chinese, valid = build_chinese(args.cache, args.refresh_tatoeba)
    english = build_english(args.cache, valid)
    for entry in chinese:
        chinese_weight = weight(entry[2])
        assert chinese_weight < 1e8, entry
    write_dict(args.output / "vime_pinyin.dict.yaml", "vime_pinyin",
               "# Generated by Scripts/build_rime_dicts.py; sources in SOURCE.txt.\n",
               [(text, code, weight(f)) for text, code, f in chinese])
    write_dict(args.output / "vime_english.dict.yaml", "vime_english",
               "# Generated by Scripts/build_rime_dicts.py; sources in SOURCE.txt.\n", english)
    with (args.output / "SOURCE.txt").open("w") as out:
        for name, (repo, commit, date, license_name) in SOURCES.items():
            out.write(f"{repo} {commit} {date} ({license_name})\n")
        out.write(f"Unihan {UNIHAN[1]} {UNIHAN[0]} sha256 {UNIHAN[2]} ({UNIHAN[3]})\n")
        out.write(f"Tencent AI Lab Embedding Corpus {TENCENT[1]} {TENCENT[0]} sha256 {TENCENT[2]} ({TENCENT[3]})\n")
        out.write(f"现代汉语常用词表 {CHANGYONG[1]} {CHANGYONG[0]} sha256 {CHANGYONG[2]} ({CHANGYONG[3]})\n")
        out.write(f"Tatoeba {collocation_source()} via Scripts/{COLLOCATIONS.name} ({TATOEBA[1]})\n")
        out.write(f"FineWeb2 cmn_Hani {FINEWEB[0]} via Scripts/{WEB_COLLOCATIONS.name} ({FINEWEB[1]})\n")
        out.write(f"Newer words collected for Vime: Scripts/{WORDS.name}\n")
        out.write(f"Bangumi wiki names: Scripts/{BANGUMI.name} (CC BY-SA 3.0)\n")
    print(f"{len(chinese)} Chinese entries, {len(english)} English words", file=sys.stderr)


if __name__ == "__main__":
    main()
