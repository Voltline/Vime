#!/usr/bin/env python3
"""Generates the English word list for glide (swipe) typing.

    python3 Scripts/build_glide_lexicon.py [--cache DIR] [--output FILE]

Writes Shared/Resources/EnglishGlideLexicon.txt: one word per line, most
frequent first, each followed by a tab and its frequency in centibels below
one occurrence per word (wordfreq's own unit: frequency = 10^(-cB/100)).

The sources are the ones Vime's Rime English dictionary already uses, fetched
at the same pinned revisions by Scripts/build_rime_dicts.py:

  rspeer/wordfreq large_en (data CC BY-SA 4.0): which words and how often.
  en-wl/wordlist, the English Speller Database formerly SCOWL (MIT-like): only
      words in its list up to size 70 are kept, in its spelling and case, so
      names keep their capital ("Monday") and contractions their apostrophe
      ("don't").

The generated list contains CC BY-SA 4.0 data and is distributed under CC BY-SA
4.0; see Shared/Resources/ThirdPartyNotices.txt.
"""

import argparse
import math
import re
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_rime_dicts as rime  # noqa: E402

LIMIT = 40000
OUTPUT = Path(__file__).resolve().parent.parent / "Shared/Resources/EnglishGlideLexicon.txt"
WORD = re.compile(r"[a-z][a-z']*[a-z]")


def build(cache):
    frequencies = rime.wordfreq_table(rime.source("wordfreq_en", cache))
    forms = rime.load_scowl(cache)
    casing = {word.lower(): word for word in rime.ENGLISH_CASING if re.fullmatch(r"[A-Za-z][A-Za-z']*", word)}
    totals = defaultdict(float)
    for token, f in frequencies.items():
        token = token.replace("’", "'")
        if not WORD.fullmatch(token):
            continue
        code = re.sub(r"[^a-z]", "", token)
        spellings = [s for s in forms.get(code, ()) if s.lower() == token]
        if token in casing:
            word = casing[token]
        elif token in spellings:
            word = token
        elif spellings:
            word = sorted(spellings, key=lambda s: (sum(c.isupper() for c in s), s))[0]
        else:
            continue
        totals[word] += f
    # "i" and contractions starting with it are single letters or lowercase
    # in wordfreq; the word list spells them with a capital.
    for word in ("I'm", "I've", "I'll", "I'd"):
        if word.lower() in frequencies:
            totals[word] = max(totals.get(word, 0), frequencies[word.lower()])
    words = sorted(totals.items(), key=lambda item: (-item[1], item[0]))[:LIMIT]
    return [(word, round(-100 * math.log10(f / 1e8))) for word, f in words]


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--cache", type=Path, default=Path("/private/tmp/vime-rime-sources"))
    parser.add_argument("--output", type=Path, default=OUTPUT)
    args = parser.parse_args()
    entries = build(args.cache)
    with args.output.open("w", encoding="utf-8") as out:
        for word, centibels in entries:
            out.write(f"{word}\t{centibels}\n")
    print(f"{len(entries)} words -> {args.output}", file=sys.stderr)


if __name__ == "__main__":
    main()
