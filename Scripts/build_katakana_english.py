#!/usr/bin/env python3
"""Build Shared/Resources/KatakanaEnglish.tsv from Scripts/katakana_english.tsv.

Usage: python3 Scripts/build_katakana_english.py /path/to/JMdict_e.gz
Download JMdict from https://www.edrdg.org/pub/Nihongo/JMdict_e.gz.

katakana_english.tsv pairs common katakana loanwords with their English
source words. It was merged from JMdict (CC BY-SA 4.0) and UniDic cwj 3.1.1
(BSD) and reviewed in 2026-12; the columns are katakana, hint (shown next to
the candidate, empty for none), typed_by (English words that type it, | apart)
and kind (where the pair came from).

The output has two kinds of lines:
  H <katakana> <english>            the hint for a candidate
  T <letters> <katakana>|<katakana>  katakana for typed English letters, best first
Letters are the English word lowercased, without spaces, hyphens, apostrophes
or dots, as they are typed. Spellings of one word are ranked by how common
they are: the lowest word cost in Shared/Resources/JapaneseLexicon.tsv (the
conversion dictionary's own costs), then a reading JMdict marks common, then
the reading listed first in its entry, then the shorter one.
"""
import collections, csv, gzip, re, sys, xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TABLE = ROOT / "Scripts/katakana_english.tsv"
OUT = ROOT / "Shared/Resources/KatakanaEnglish.tsv"
LEXICON = ROOT / "Shared/Resources/JapaneseLexicon.tsv"
KATAKANA = re.compile(r"^[ァ-ヺー]+$")


def letters(word):
    return re.sub(r"[\s\-'.’]", "", word.lower())


def lexicon_costs(wanted):
    """The lowest cost of each wanted surface; rows are reading, then surface and cost pairs."""
    costs = {}
    with LEXICON.open(encoding="utf-8") as lexicon:
        for line in lexicon:
            columns = line.rstrip("\n").split("\t")
            for surface, cost in zip(columns[1::2], columns[2::2]):
                if surface in wanted and cost.isdigit():
                    costs[surface] = min(costs.get(surface, int(cost)), int(cost))
    return costs


def jmdict_ranks(path):
    """(common, position in entry) for each katakana reading; lower is better."""
    ranks = {}
    for _, element in ET.iterparse(gzip.open(path)):
        if element.tag != "entry":
            continue
        for position, r_ele in enumerate(element.findall("r_ele")):
            reading = r_ele.findtext("reb")
            if reading and KATAKANA.match(reading):
                rank = (0 if r_ele.findall("re_pri") else 1, position)
                ranks[reading] = min(ranks.get(reading, rank), rank)
        element.clear()
    return ranks


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    ranks = jmdict_ranks(sys.argv[1])
    hints, typed = {}, collections.defaultdict(set)
    with TABLE.open(encoding="utf-8") as table:
        for row in csv.DictReader(table, delimiter="\t"):
            katakana, hint = row["katakana"], row["hint"].strip()
            if hint:
                hints[katakana] = hint
            for word in filter(None, (w.strip() for w in row["typed_by"].split("|"))):
                key = letters(word)
                if len(key) >= 2 and key.isascii() and key.isalpha():
                    typed[key].add(katakana)
    costs = lexicon_costs(set().union(*typed.values()))
    lines = [f"H\t{k}\t{hints[k]}" for k in sorted(hints)]
    for key in sorted(typed):
        def order(katakana):
            return (costs.get(katakana, 99999), *ranks.get(katakana, (2, 99)), len(katakana), katakana)
        lines.append(f"T\t{key}\t" + "|".join(sorted(typed[key], key=order)))
    OUT.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"{len(hints)} hints, {len(typed)} typed words -> {OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
