"""Generate a spelling-only glide vocabulary from the app's pinned Rime sources."""
import argparse
import math
from pathlib import Path

import build_rime_dicts as rime


def generate(cache, size):
    def readings(key):
        for line in rime.lines(rime.source(key, cache)):
            code, values = line.split(":", 1)
            sounds = list(filter(None, map(rime.syllable, values.split(","))))
            if sounds:
                yield chr(int(code[2:], 16)), sounds

    chars = dict(readings("tghz"))
    primary = dict(readings("mandarin"))
    valid = {s for sounds in chars.values() for s in sounds} - {"m", "n", "ng", "hm", "hng"}
    phrases = rime.load_phrases("phrases", cache, chars, valid)
    cedict = rime.load_phrases("cedict", cache, chars, valid)
    singles = {s for s in valid if len(s) >= 2}
    weights = dict.fromkeys(singles, 1.0)
    for word, frequency in rime.load_essay(cache).items():
        if not 1 <= len(word) <= 4 or not all(c in chars for c in word):
            continue
        options = phrases.get(word) or cedict.get(word)
        parts = options[0].split() if options else [primary.get(c, chars[c])[0] for c in word]
        spelling = "".join(parts)
        if len(spelling) >= 2 and all(s in valid for s in parts):
            # One prior per path. Do not boost paths with many rare homophones.
            weights[spelling] = max(frequency, weights.get(spelling, 0.0))
    order = sorted(weights, key=lambda s: (-weights[s], s))
    chosen = singles.union([s for s in order if s not in singles][:size - len(singles)])
    total = math.fsum(weights[s] for s in chosen)
    for spelling in order:
        if spelling in chosen:
            yield f"{spelling}\t{round(100 * math.log10(total / weights[spelling]))}\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--size", type=int, choices=(40000, 60000, 80000), default=60000)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    args.output.write_text("".join(generate(args.cache, args.size)), encoding="utf8")
