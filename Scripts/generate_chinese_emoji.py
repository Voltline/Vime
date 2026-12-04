#!/usr/bin/env python3
"""Build the Chinese word -> emoji tables from Unicode CLDR annotations.

Inputs are cldr-json's annotations and annotationsDerived files for one locale
(https://github.com/unicode-org/cldr-json, cldr-annotations-full and
cldr-annotations-derived-full). Run once for zh and once for zh-Hant:

    python3 Scripts/generate_chinese_emoji.py annotations-zh.json annotationsDerived-zh.json \
        --output Shared/Resources/ChineseEmojiHans.tsv --version 49.0.0

Each output line is a word, a tab, and up to three emoji in the bundled
catalog's spelling, best first: the emoji whose own name is the word, then
the catalog's order. A flag is offered for its place's name ("旗: 中国" → 中国,
"中国香港特别行政区" → 香港), not for 旗. Skin-tone variants and words without
Chinese or with a label's colon are left out.

--review adds a reviewed table (made by a local, uncommitted annotation tool): word, emoji,
score 0-3 and source per line. Its score then ranks and filters every pair it
covers, CLDR's included; score 0 drops a pair.

--pinyin-output also writes toneless full pinyin -> emoji (yan -> 🚬 🧂), so
an emoji shows for what was typed, wherever its word sits among the
candidates. Readings come from the pinned build sources Scripts/build_rime_dicts.py
caches (--pinyin-sources): mozillazg/phrase-pinyin-data pinyin.txt and
pinyin-data kTGHZ2013 / kMandarin_8105 (MIT); words are ordered by
rime-essay-simp counts.
"""
import argparse
import json
import re
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("annotations", type=Path)
parser.add_argument("derived", type=Path)
parser.add_argument("--catalog", type=Path, default=Path("Shared/Resources/EmojiCatalog.json"))
parser.add_argument("--output", type=Path, required=True)
parser.add_argument("--version", required=True)
parser.add_argument("--limit", type=int, default=3)
parser.add_argument("--review", type=Path)
parser.add_argument("--pinyin-output", type=Path)
parser.add_argument("--pinyin-sources", type=Path, default=Path("/private/tmp/vime-rime-sources"))
args = parser.parse_args()

catalog = json.loads(args.catalog.read_text(encoding="utf-8"))
order = {}
for group in catalog["groups"]:
    for item in group["items"]:
        order.setdefault(item["text"], len(order))

def spelling(text):
    """CLDR drops U+FE0F; the catalog keeps the fully-qualified form."""
    if text in order:
        return text
    if text + "\ufe0f" in order:
        return text + "\ufe0f"
    return None

skin = re.compile("[\U0001F3FB-\U0001F3FF]")
flag = re.compile("[\U0001F1E6-\U0001F1FF\U000E0061-\U000E007A]")

def place(label):
    """旗: 中国 → 中国; 旗子：中國香港特別行政區 → 香港. None when there is no place."""
    parts = re.split(r"[:：]\s*", label, maxsplit=1)
    if len(parts) != 2:
        return None
    name = re.sub("特别行政区$|特別行政區$", "", parts[1].strip())
    if name != parts[1].strip():
        name = re.sub("^中国|^中國", "", name)
    return name or None
han = re.compile(r"[\u3400-\u9fff\uf900-\ufaff]")
words = {}
locale = None
for path, key in ((args.annotations, "annotations"), (args.derived, "annotationsDerived")):
    data = json.loads(path.read_text(encoding="utf-8"))[key]
    locale = locale or data["identity"]["language"]
    for text, entry in data["annotations"].items():
        if skin.search(text):
            continue
        emoji = spelling(text)
        if emoji is None:
            continue
        if flag.search(text):
            # Flags share one keyword, 旗; only the place's name says which.
            for label in entry.get("tts", []):
                name = place(label)
                if name and han.search(name):
                    words.setdefault(name, {})[emoji] = 0
            continue
        names = set(entry.get("tts", []))
        for word in set(entry.get("default", [])) | names:
            word = word.strip()
            if not han.search(word) or re.search(r"[\s:：]", word):
                continue
            words.setdefault(word, {})[emoji] = 0 if word in names else 1

# Reviewed pairs: score 3 is the emoji people mean, 1 a loose fit, 0 wrong.
if args.review:
    review = {}
    for line in args.review.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or not line.strip():
            continue
        word, emoji, score, _source = line.split("\t")
        emoji = spelling(emoji)
        if emoji and not skin.search(emoji):
            review[(word, emoji)] = int(score)
    for (word, emoji), score in review.items():
        if score == 0:
            words.get(word, {}).pop(emoji, None)
        else:
            # 3 → 0 ranks above CLDR's own names (0) by catalog order ties.
            words.setdefault(word, {})[emoji] = {3: -1, 2: 0.5, 1: 2}[score]
    words = {word: found for word, found in words.items() if found}

def ranked(word):
    return sorted(words[word], key=lambda e: (words[word][e], order[e]))

lines = [word + "\t" + " ".join(ranked(word)[: args.limit]) for word in sorted(words)]
sources = f"Unicode CLDR {args.version} emoji annotations ({locale}), Unicode License V3"
if args.review:
    sources += f", reviewed by {args.review.name}"
header = f"# {sources}. Built by Scripts/generate_chinese_emoji.py"
args.output.write_text(header + "\n" + "\n".join(lines) + "\n", encoding="utf-8")
print(f"{args.output}: {len(lines)} words")

if args.pinyin_output:
    import unicodedata

    def cached(name):
        found = sorted(args.pinyin_sources.glob(f"*{name}"))
        if not found:
            raise SystemExit(f"{name} not in {args.pinyin_sources}; run Scripts/build_rime_data.sh once")
        return found[0].read_text(encoding="utf-8")

    def toneless(syllable):
        plain = "".join(c for c in unicodedata.normalize("NFD", syllable) if not unicodedata.combining(c))
        return plain.replace("ü", "v").lower()

    def char_readings(name):
        table = {}
        for line in cached(name).splitlines():
            m = re.match(r"U\+([0-9A-F]+): ([^#]+)", line)
            if m:
                table[chr(int(m.group(1), 16))] = [toneless(r) for r in m.group(2).strip().split(",")]
        return table

    phrases = {}
    for line in cached("phrase-pinyin-data_4afa3226ce53c9138b939e83c3bb294dbe0da511_pinyin.txt").splitlines():
        if ": " in line and not line.startswith("#"):
            word, reading = line.split(": ", 1)
            phrases.setdefault(word, "".join(toneless(r) for r in reading.split()))
    every = char_readings("kTGHZ2013.txt")
    common = char_readings("kMandarin_8105.txt")
    counts = {}
    for line in cached("essay-zh-hans.txt").splitlines():
        word, _, count = line.partition("\t")
        counts[word] = int(count or 0)

    def readings(word):
        if len(word) == 1:
            return set(every.get(word, []))
        if word in phrases:
            return {phrases[word]}
        if all(c in common for c in word):
            return {"".join(common[c][0] for c in word)}
        return set()

    # Each key lists its words' emoji by fit (a reviewed 3 first), then by
    # how common the word is.
    keys = {}
    for word in words:
        if not re.fullmatch(r"[\u3400-\u9fff]+", word) or len(word) > 6:
            continue
        for key in readings(word):
            for emoji in ranked(word)[: args.limit]:
                keys.setdefault(key, []).append((words[word][emoji], -counts.get(word, 0), order[emoji], emoji))
    out = []
    for key in sorted(keys):
        chosen = []
        for *_, emoji in sorted(keys[key]):
            if emoji not in chosen:
                chosen.append(emoji)
        out.append(key + "\t" + " ".join(chosen[: args.limit]))
    header = (f"# Toneless pinyin -> emoji from the words above. Readings: mozillazg/phrase-pinyin-data and "
              f"pinyin-data (MIT); order: rime-essay-simp counts. Built by Scripts/generate_chinese_emoji.py")
    args.pinyin_output.write_text(header + "\n" + "\n".join(out) + "\n", encoding="utf-8")
    print(f"{args.pinyin_output}: {len(out)} keys")
