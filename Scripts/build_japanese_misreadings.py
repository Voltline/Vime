#!/usr/bin/env python3
"""Build Shared/Resources/JapaneseMisreadings.tsv from Mozc's reading corrections.

Mozc's dictionary_oss/reading_correction.tsv lists words with a common
misreading (雰囲気 ふいんき, read ふんいき). The keyboard offers the word after
the first five candidates when the misreading is typed whole; see
JapaneseMisreadings.swift in Vime-Engine.

The source is pinned to the Mozc revision of DictionarySource.json (BSD-3-Clause;
dictionary data under the NAIST IPAdic and ICOT terms, Vime/Resources/Licenses/mozc.txt).
Mozc's general entries end before 武井咲; the rows after it are mostly personal,
company and place names, of which only the common words in KEEP_AFTER are kept.

Usage, from the repository root:
  python3 Scripts/build_japanese_misreadings.py [reading_correction.tsv]
Without a path the file is downloaded (network required).
"""
import hashlib
import json
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "Shared/Resources/JapaneseMisreadings.tsv"
SOURCE = ROOT / "Shared/Resources/DictionarySource.json"
SHA256 = "08066c2af7e6d3eba0ff7b1a9e10d876436b639d036680d1f7f91a8306ec22d7"
NAMES_START = "武井咲"
KEEP_AFTER = {"やむを得ない", "押印", "重版出来", "乱高下", "逆日歩", "博士課程", "数独", "地の文",
              "ブロック塀", "電気力線", "木ネジ", "金地金", "治工具", "出音"}
DROP = {"春日局"}


def source_bytes(revision):
    if len(sys.argv) > 1:
        return Path(sys.argv[1]).read_bytes()
    url = f"https://raw.githubusercontent.com/google/mozc/{revision}/src/data/dictionary_oss/reading_correction.tsv"
    with urllib.request.urlopen(url) as response:
        return response.read()


def main():
    revision = json.loads(SOURCE.read_text(encoding="utf-8"))["revision"]
    data = source_bytes(revision)
    digest = hashlib.sha256(data).hexdigest()
    if digest != SHA256:
        sys.exit(f"reading_correction.tsv checksum {digest} is not the pinned {SHA256}")
    rows = [line.split("\t") for line in data.decode("utf-8").splitlines()
            if line.strip() and not line.startswith("#")]
    names = next(i for i, row in enumerate(rows) if row[0] == NAMES_START)
    seen, kept = set(), []
    for index, row in enumerate(rows):
        if len(row) < 3 or row[1] == row[2] or row[0] in DROP:
            continue
        if index >= names and row[0] not in KEEP_AFTER:
            continue
        if (row[0], row[1]) in seen:
            continue
        seen.add((row[0], row[1]))
        kept.append(row[:3])
    header = ("# word\tmisreading\treading\n"
              f"# From Mozc {revision[:12]} src/data/dictionary_oss/reading_correction.tsv "
              "(BSD-3-Clause; NAIST IPAdic and ICOT terms).\n"
              "# Built by Scripts/build_japanese_misreadings.py; personal, company and other proper names left out.\n")
    OUT.write_text(header + "".join("\t".join(row) + "\n" for row in kept), encoding="utf-8")
    print(f"{OUT.relative_to(ROOT)}: {len(kept)} of {len(rows)} rows")


if __name__ == "__main__":
    main()
