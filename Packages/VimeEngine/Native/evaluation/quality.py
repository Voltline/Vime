"""Grouped Mandarin, Cantonese, shape input and Japanese candidate checks."""
import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from compare import HERE, parse_frames, score
from matrix import prepare, read


def corpus():
    samples = {}
    for line in (HERE / "quality.tsv").read_text(encoding="utf8").splitlines():
        layout, size, keys, surfaces = line.split("\t")
        name = layout + "-" + keys
        if name in samples or not keys or size not in ("short", "long") or not all(surfaces.split("|")):
            raise ValueError(line)
        samples[name] = dict(id=name, layout=layout, group=size, actions=list(keys), accept=surfaces.split("|"))
    return list(samples.values())


def compact(cases, frames):
    if set(frames) != {case["id"] for case in cases}:
        raise ValueError("legacy capture does not cover the corpus")
    results = {}
    for case in cases:
        name = case["id"]
        if score(case, frames[name]) is None:
            raise ValueError("incomplete reference " + name)
        # A four-key Wubi code can commit before the last frame. Compare
        # what would reach the document if the user chose each candidate.
        committed = ""
        for frame in frames[name]:
            for edit in frame["edits"]:
                if edit == ":delete":
                    committed = committed[:-1]
                elif edit == ":return":
                    raise ValueError("unexpected newline " + name)
                else:
                    committed += edit
        last = frames[name][-1]
        results[name] = [committed + word for word in last["candidates"][:5]]
        if committed and not last["preedit"] and not results[name]:
            results[name] = [committed]
    return results


def metrics(ranks):
    return dict(top1=ranks.count(1), top5=sum(r > 0 for r in ranks),
                mrr5=round(sum(1/r for r in ranks if r) / len(ranks), 4))


def summarize(cases, reference, current):
    ids = {c["id"] for c in cases}
    if set(reference) != ids or set(current) != ids:
        raise ValueError("case and capture IDs differ")
    groups = defaultdict(list)
    changes, misses = {}, {}
    for case in cases:
        name = case["id"]
        def rank(items):
            return next((i for i, text in enumerate(items[:5], 1) if text in case["accept"]), 0)
        old, new = rank(reference[name]), rank(current[name])
        groups[case["layout"] + "/" + case["group"]].append((old, new))
        if (new or 6) > (old or 6):
            changes[name] = dict(before=old, after=new)
        if new != 1:
            misses[name] = dict(target=case["accept"], top=current[name][:5], previous_rank=old, rank=new)
    report = {}
    for group, pairs in sorted(groups.items()):
        before, after = map(metrics, map(list, zip(*pairs)))
        report[group] = dict(count=len(pairs), legacy=before, native=after)
    regression = [k for k, v in report.items() if any(v["native"][m] < v["legacy"][m] for m in ("top1", "top5"))]
    return dict(groups=report, regressed_groups=regression, rank_drops=changes, review=misses)


def selection_cases(cases, current):
    """Replay a direct tap on the first acceptable visible candidate."""
    result = []
    for case in cases:
        name = case["id"]
        for index, word in enumerate(current[name][:5]):
            if word in case["accept"]:
                result.append(dict(id=name, layout=case["layout"], group=case["group"],
                                   actions=[*case["actions"], f":pick={index}"], document=word))
                break
    return result


def verify_selections(cases, targets, states):
    by_id = {case["id"]: case for case in targets}
    groups = defaultdict(lambda: dict(cases=0, direct=0, missing=0, failed=0))
    failures = {}
    for case in cases:
        name = case["id"]
        group = groups[case["layout"] + "/" + case["group"]]
        group["cases"] += 1
        if name not in by_id:
            group["missing"] += 1
            continue
        target = by_id[name]
        frames = parse_frames(states[name], target)
        # A prefix can match the target text yet leave an unwanted suffix.
        if (score(target, frames) != 1 or frames[-1]["preedit"] or
                frames[-1]["edits"] != [target["document"]] or frames[-1]["candidates"]):
            failures[name] = dict(expected=target["document"], final=frames[-1] if frames else None)
            group["failed"] += 1
        else:
            group["direct"] += 1
    return dict(groups=dict(sorted(groups.items())), failures=failures)


def replay_batch(replay, pack, cases):
    if not cases:
        return {}
    with TemporaryDirectory() as directory:
        steps, trace = (Path(directory) / name for name in ("actions.tsv", "trace.txt"))
        steps.write_text(prepare(cases), encoding="utf8")
        with trace.open("wb") as f:
            subprocess.run([replay, pack, "--batch", steps], check=True, stdout=f, timeout=120)
        return read(cases, trace, "base")[0]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    commands = p.add_mutually_exclusive_group(required=True)
    commands.add_argument("--cases", action="store_true")
    commands.add_argument("--combined", action="store_true", help="include the original matrix cases")
    commands.add_argument("--compact", type=Path)
    commands.add_argument("--native", type=Path, nargs=2, metavar=("REPLAY", "DICTIONARY"))
    p.add_argument("--check", action="store_true", help="fail on a group regression or incorrect selection")
    p.add_argument("--selections", action="store_true", help="emit direct selection cases for replay")
    args = p.parse_args()
    if args.selections and (not args.native or args.check):
        p.error("--selections requires --native without --check")
    cases = corpus()
    if args.combined:
        original = json.loads((HERE / "cases.json").read_text())
        cases = original + [dict(c, id="expanded-" + c["id"]) for c in cases]
    if args.cases or args.combined:
        print(json.dumps(cases, ensure_ascii=False))
        return
    if args.compact:
        captured = compact(cases, json.loads(args.compact.read_text()))
        print(json.dumps(captured, ensure_ascii=False, sort_keys=True, indent=1))
        return
    baseline = json.loads((HERE / "quality-reference.json").read_text())
    replay, pack = args.native
    states = replay_batch(replay, pack, cases)
    current = compact(cases, {c["id"]: parse_frames(states[c["id"]], c) for c in cases})
    targets = selection_cases(cases, current)
    if args.selections:
        print(json.dumps(targets, ensure_ascii=False))
        return
    report = summarize(cases, baseline, current)
    report["selections"] = verify_selections(cases, targets, replay_batch(replay, pack, targets))
    with pack.open("rb") as f:
        digest = hashlib.sha256()
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    report.update(cases=len(cases), steps=sum(len(c["actions"]) for c in cases), sha256=digest.hexdigest())
    print(json.dumps(report, ensure_ascii=False, indent=2))
    if args.check and (report["regressed_groups"] or report["selections"]["failures"]):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
