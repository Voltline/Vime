"""Paired live-session metrics. Reports do not contain candidate text."""
import argparse
import json
import math
from pathlib import Path


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def paired(reference, result, k):
    wins = losses = hits = 0
    for before, after in zip(reference, result):
        old, new = 0 < before <= k, 0 < after <= k
        hits += new
        wins += new and not old
        losses += old and not new
    return f"{hits} (+{wins}/-{losses})"


def compare(rows):
    old, new, shadow = zip(*rows)
    base = [x["rank"] for x in old]
    same_run = [x["rank"] for x in shadow]
    variants = {
        "old": base,
        "new": [x["rank"] for x in new],
        "shadow-base": same_run,
    }
    for name in ("fixed", "single", "joint"):
        variants[name] = [x["probe"][name] if "probe" in x else x["rank"] for x in shadow]
    for name, ranks in variants.items():
        print(f"{name:12} vs old: top1 {paired(base, ranks, 1)} top5 {paired(base, ranks, 5)}",
              f"vs shadow-base: {paired(same_run, ranks, 1)} {paired(same_run, ranks, 5)}")
    for name, samples in (("old", old), ("new", new), ("shadow-base", shadow)):
        print(name, "early top1/top5, lead changes:",
              sum(x["earlyRank"] == 1 for x in samples), sum(x["earlyRank"] > 0 for x in samples),
              sum(x["changed"] for x in samples))
    probes = [x["probe"] for x in shadow if "probe" in x]
    novel = [p for p in probes if p["generated"] and not p["inPool"]]
    if probes:
        print("generated outside pool reaching joint top1/top5:",
              sum(p["joint"] == 1 for p in novel), sum(p["joint"] > 0 for p in novel))
        lost = [x for a, b, x in rows if a["rank"] == 1 and b["rank"] != 1]
        recovered = [x for x in lost if x.get("probe", {}).get("joint", x["rank"]) == 1]
        print("old-only top1, recovered by joint:", len(lost), len(recovered))
        times = sorted(p["ms"] for p in probes)
        print("attempted, valid, generated outside pool, joint lead changes, p95 ms:",
              len(probes), sum(p["accepted"] for p in probes),
              sum(p["generated"] and not p["inPool"] for p in probes),
              sum(p["changed"] for p in probes), round(times[math.ceil(.95 * len(times)) - 1], 2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("old", "new", "search"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    reports = [load(path) for path in (args.old, args.new, args.search)]
    expected = []
    for file in ("typing.tsv", "control.tsv"):
        for line in Path(__file__).with_name(file).read_text(encoding="utf-8").splitlines():
            group, _, reading = line.split("\t")
            parts = reading.split()
            initials = "".join(p[0] for p in parts)
            expected.extend([(group, "full", "".join(parts)), (group, "initials", initials),
                             (group, "mixed", parts[0] + initials[1:])])
    for report in reports:
        if [(x["group"], x["mode"], x["keys"]) for x in report] != expected:
            parser.error("incomplete or misaligned corpus")
    if not any("probe" in x for x in reports[2]):
        parser.error("missing search probes")
    rows = list(zip(*reports))
    print("all", len(rows))
    compare(rows)
    for field in ("mode", "group"):
        for value in sorted({x[field] for x in reports[0]}):
            subset = [row for row in rows if row[0][field] == value]
            print(value, len(subset))
            compare(subset)


if __name__ == "__main__":
    main()
