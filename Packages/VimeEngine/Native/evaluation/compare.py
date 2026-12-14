"""Replay synthetic cases or compare two platform captures, including missing cases."""
import argparse
from collections import defaultdict
from pathlib import Path
import json
import re
import subprocess

HERE = Path(__file__).resolve().parent
FIELDS = ("action", "preedit", "edits", "candidates", "syllables")


def native(exe, dictionary, case):
    layout = {"fullPinyin": "zh", "kana": "ja"}.get(case["layout"], case["layout"])
    command = [exe, dictionary, layout, *case["actions"]]
    run = subprocess.run(command, capture_output=True, encoding="utf-8", timeout=30)
    if run.returncode < 0:
        raise RuntimeError(f'{case["id"]} crashed with signal {-run.returncode}')
    if run.returncode:
        return {"error": run.stderr.strip() or "unsupported layout"}
    return parse_frames(run.stdout, case)


def parse_frames(output, case):
    frames = []
    for line in output.splitlines():
        if line.startswith("  ["):
            item = re.fullmatch(r"  \[(\d+)\] (.+) / (.+)  keys=(\d+) cost=(\d+)", line)
            if not item:
                raise ValueError(line)
            if int(item[1]) < 5:
                frames[-1]["candidates"].append(item[2])
        elif line.startswith("  caret="):
            # Legacy captures have no caret field. Explicit caret scenarios
            # opt into recording the additional state.
            if any(step.startswith(":caret=") for step in case["actions"]):
                frames[-1]["caret"] = int(line.split("=", 1)[1])
        elif line.startswith("  syllables="):
            frames[-1]["syllables"] = line.split("=", 1)[1].split()
        else:
            action, commit, preedit = line.split("\t")
            assert commit.startswith("commit=") and preedit.startswith("preedit=")
            frames.append(dict(action=action, edits=[commit[7:]] if commit[7:] else [],
                               preedit=preedit[8:], candidates=[], syllables=[]))
    return frames


def normalized(capture):
    for frames in capture.values():
        if isinstance(frames, list):
            for event in frames:
                event["candidates"] = [re.sub(r"^(?:[0-9]{4}年[0-9]{1,2}月[0-9]{1,2}日|[0-9]{4}/[0-9]{2}/[0-9]{2})$", "<date>", item)
                                       for item in event["candidates"]]
    return capture


def score(case, frames):
    if not isinstance(frames, list) or len(frames) != len(case["actions"]):
        return None
    if [frame["action"] for frame in frames] != case["actions"]:
        raise ValueError("capture and case inputs differ: " + case["id"])
    if "accept" in case:
        return next((i for i, item in enumerate(frames[-1]["candidates"][:5], 1)
                     if item in case["accept"]), 0)
    if "insertions" in case:
        return int([f["edits"] for f in frames] == [[c] for c in case["insertions"]])
    if "preedit" in case:
        return int(frames[-1]["preedit"] == case["preedit"])
    return int([event for frame in frames for event in frame["edits"]] == [case["document"]])


def first_difference(expected, actual):
    if not isinstance(actual, list):
        return actual or {"error": "missing"}
    for step, (old, new) in enumerate(zip(expected, actual), 1):
        for field in FIELDS:
            if old[field] != new[field]:
                return dict(step=step, field=field, before=old[field], after=new[field])
    if len(expected) != len(actual):
        return {"error": "wrong number of events"}
    return None


def report(cases, baseline, capture):
    groups = defaultdict(list)
    differences = {}
    for example in cases:
        key = example["id"]
        ref, result = baseline[key], capture.get(key)
        old, new = score(example, ref), score(example, result)
        if old is None:
            raise ValueError("incomplete baseline: " + key)
        group = example["layout"] if "accept" in example else "edits/preedit"
        groups[group].append((old, new))
        diff = first_difference(ref, result)
        if diff:
            differences[key] = dict(diff, previous_rank=old, rank=new)
    summary = {}
    for name, pairs in groups.items():
        summary[name] = dict(total=len(pairs), missing=sum(b is None for _, b in pairs),
                             old_top1=sum(a == 1 for a, _ in pairs), top1=sum(b == 1 for _, b in pairs),
                             old_top5=sum(a > 0 for a, _ in pairs), top5=sum(bool(b) for _, b in pairs),
                             mrr5=round(sum(1 / b if b else 0 for _, b in pairs) / len(pairs), 4))
    return dict(groups=summary, first_differences=differences)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--native", nargs=2, metavar=("REPLAY", "DICTIONARY"))
    source.add_argument("--capture", type=Path)
    parser.add_argument("--baseline", type=Path, default=HERE / "reference.json")
    parser.add_argument("--save", type=Path)
    parser.add_argument("--strict", action="store_true", help="fail on any per-step difference")
    args = parser.parse_args()
    cases = json.loads((HERE / "cases.json").read_text())
    expected = json.loads(args.baseline.read_text())
    keys = {case["id"] for case in cases}
    if len(keys) != len(cases) or keys != set(expected):
        raise ValueError("reference does not match current corpus")
    actual = (json.loads(args.capture.read_text()) if args.capture else
              {case["id"]: native(*args.native, case) for case in cases})
    normalized(actual)
    if set(actual) - keys:
        raise ValueError("extra capture cases")
    if args.save:
        args.save.write_text(json.dumps(actual, ensure_ascii=False, sort_keys=True) + "\n")
    result = report(cases, expected, actual)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    if args.strict and result["first_differences"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
