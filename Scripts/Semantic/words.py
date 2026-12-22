"""The semantic table's word list: every Han word of two or more characters in the repository's
collocation counts (Scripts/rime_collocations.txt and _web.txt, counted from
Tatoeba and web text; see their headers), most frequent first. This is the
list the P2 research used (23,293 words).

Usage: python3 Scripts/Semantic/words.py > words.txt
"""
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FILES = [ROOT / "rime_collocations.txt", ROOT / "rime_collocations_web.txt"]


def is_cjk(word):
    return len(word) >= 2 and all("\u4e00" <= ch <= "\u9fff" for ch in word)


def ranked():
    counts = Counter()
    for path in FILES:
        for line in path.read_text(encoding="utf-8").splitlines():
            if line.startswith("#") or not line.strip():
                continue
            parts = line.split("\t")
            if len(parts) != 2:
                continue
            for word in parts[0].split():
                if is_cjk(word):
                    counts[word] += float(parts[1])
    return [w for w, _ in counts.most_common()]


if __name__ == "__main__":
    print("\n".join(ranked()))
