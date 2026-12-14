"""Prepare batch input and audit native captures from multiple platforms."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import re
from compare import HERE, parse_frames, score


def prepare(cases):
    lines = []
    for case in cases:
        lang = {"fullPinyin": "zh", "kana": "ja"}.get(case["layout"], case["layout"])
        fields = [lang, *case["actions"]]
        if any(not s or any(c in s for c in "\0\t\r\n") for s in fields):
            raise ValueError(case["id"])
        lines.append("\t".join(fields))
    return "\n".join(lines) + "\n"


def read(cases, path, mode):
    data = path.read_text(encoding="utf-8")
    sections = data.split("@case ")
    if sections[0] or len(sections) != len(cases) + 1:
        raise ValueError(f"{path}: incomplete capture")
    timings, scores, ranks, states, top5 = {}, {}, {}, {}, {}
    for i, (case, chunk) in enumerate(zip(cases, sections[1:])):
        key = case["id"]
        number, _, lines = chunk.partition("\n")
        if number != str(i):
            raise ValueError(f"{path}: unexpected case at {i}")
        clean = []
        for line in lines.splitlines():
            if not line.startswith("  score="):
                clean.append(line)
                continue
            match = re.fullmatch(r"  score=0 us=(\d+) rows=(\d+) (.+)", line)
            if not match or key in scores or mode == "base":
                raise ValueError(f"{path}: failed scoring for {key}")
            values = list(map(float, match[3].split()))
            if len(values) != int(match[2]) or not 2 <= len(values) <= 8 or not all(map(math.isfinite, values)):
                raise ValueError(f"{key}: invalid scores")
            scores[key], timings[key] = values, int(match[1])
        states[key] = "\n".join(clean) + "\n"
        frames = parse_frames(states[key], case)
        ranks[key] = score(case, frames)
        if ranks[key] is None or sum(x.startswith("  caret=") for x in clean) != len(frames):
            raise ValueError(f"{key}: input/caret mismatch")
        if "accept" in case:
            top5[key] = frames[-1]["candidates"]
            if case["layout"] in ("fullPinyin", "nineKey", "shuangpin", "bopomofo", "romaji", "kana"):
                expected = "ja" if case["layout"] in ("romaji", "kana") else "zh"
                # Only candidates with the same consumed range as the
                # first can be reranked. One match has no alternative.
                last = states[key].rsplit("  syllables=", 1)[-1]
                counts = re.findall(r"  keys=(\d+) cost=\d+$", last, re.M)
                eligible = len(counts) >= 2 and counts[0] == counts[1]
                if (mode == expected and eligible) != (key in scores):
                    raise ValueError(f"{key}: missing or unexpected model result")
            elif key in scores:
                raise ValueError(f"{key}: no model for this layout")
    return states, ranks, top5, timings, scores


def audit(cases, root, platforms, modes):
    results = {}
    baseline = None
    for mode in modes:
        result = results[mode] = {}
        first = None
        for platform in platforms:
            states, ranks, top, timings, scores = read(cases, root / f"{platform}-{mode}.txt", mode)
            if first is None:
                first = (states, scores)
            if baseline is None:
                baseline = top
            changed = [k for k in states if states[k] != first[0][k]]
            if changed or {k: len(v) for k,v in scores.items()} != {k: len(v) for k,v in first[1].items()}:
                raise ValueError(f"{platform} {mode}: divergent steps or coverage {changed}")
            delta = max((abs(x-y) for k in scores for x,y in zip(scores[k], first[1][k])), default=0)
            ordered = sorted(timings.values())
            result[platform] = dict(
                cases=len(cases), steps=sum(len(c["actions"]) for c in cases),
                trace_sha256=hashlib.sha256("".join(states.values()).encode()).hexdigest(),
                top1=sum(ranks[k] == 1 for k in top), top5=sum(ranks[k] > 0 for k in top),
                edit_pass=sum(ranks[k] == 1 for k in ranks if k not in top),
                changed_top1=[k for k in top if top[k][:1] != baseline[k][:1]],
                changed_lists=sum(top[k] != baseline[k] for k in top),
                scored=len(scores), rows=sum(map(len, scores.values())), max_score_delta=round(delta, 6),
                us={p: ordered[math.ceil(len(ordered)*p/100)-1] for p in (50,95,99)} if ordered else {})
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prepare", type=Path)
    parser.add_argument("--captures", type=Path)
    parser.add_argument("--platforms", nargs="+", default=["host", "sim", "droid"])
    parser.add_argument("--dictionary-only", action="store_true")
    parser.add_argument("--cases", type=Path, default=HERE / "cases.json")
    args = parser.parse_args()
    cases = json.loads(args.cases.read_text())
    if args.prepare:
        args.prepare.write_text(prepare(cases), encoding="utf-8")
    if args.captures:
        modes = ["base"] if args.dictionary_only else ["base", "zh", "ja"]
        print(json.dumps(audit(cases, args.captures, args.platforms, modes), indent=2, ensure_ascii=False))
    if not args.prepare and not args.captures:
        parser.error("choose --prepare or --captures")
