#!/usr/bin/env python3
"""Reports for Scripts/eval.sh runs. Prints counts, rates, p values and case
ids only, never the text of a case: the cases come from a private corpus.

    eval_report.py report RUN_DIR [--base BASE_RUN_DIR]
    eval_report.py estimate CASES DEVICES       minutes for CASES cases on DEVICES phones

A run directory holds cases.json and out_<start>.jsonl files written by
the eval client (Vime/Testing/ZhEvalRunner.swift): one JSON object per case
with id, kind, text,
prod (the keyboard's candidates), gen (generation's candidates) and genMs.

Cases are grouped by kind (full pinyin, abbreviated), or for the typo preset
by the letter their id starts with. With --base, each group is compared case
by case: gains and losses of top-1 hits, and the exact two-sided McNemar p
value over those discordant pairs. The report is also written to
RUN_DIR/report.md and RUN_DIR/report.json.
"""
import argparse
import glob
import json
import math
import os
import statistics
import sys

# Seconds per case on one phone, from 2026-12 runs on iPhone 16 Pro Max and
# 13 Pro (774 cases in 1100-1270 s), plus install, copy and launch.
SECONDS_PER_CASE = 1.6
SETUP_SECONDS = 120
TYPO_KINDS = {"i": "typo-insert", "s": "typo-substitute", "w": "typo-swap", "o": "typo-omit"}


def load(run):
    rows = {}
    for path in sorted(glob.glob(os.path.join(run, "out_*.jsonl"))):
        for line in open(path):
            row = json.loads(line)
            rows[row["id"]] = row
    cases = json.load(open(os.path.join(run, "cases.json")))
    return rows, len(cases)


def group_of(row):
    letter = row["id"][0]
    return TYPO_KINDS.get(letter, row["kind"])


def hit(row, column, k=1):
    return row["text"] in row[column][:k]


def mcnemar(gains, losses):
    """Exact two-sided McNemar test: binomial over the discordant pairs."""
    n = gains + losses
    if n == 0:
        return 1.0
    tail = sum(math.comb(n, i) for i in range(min(gains, losses) + 1)) / 2 ** n
    return min(1.0, 2 * tail)


def summarize(rows):
    groups = {}
    for row in rows.values():
        groups.setdefault(group_of(row), []).append(row)
    out = {}
    for name, R in sorted(groups.items()):
        ms = sorted(r["genMs"] for r in R)
        out[name] = {
            "n": len(R),
            "keyboard_top1": sum(hit(r, "prod") for r in R) / len(R),
            "keyboard_top3": sum(hit(r, "prod", 3) for r in R) / len(R),
            "generation_top1": sum(hit(r, "gen") for r in R) / len(R),
            "gen_ms_p50": statistics.median(ms),
            "gen_ms_p95": ms[max(0, int(len(ms) * 0.95) - 1)],
        }
    return out


def compare(base, new):
    ids = sorted(set(base) & set(new))
    out = {}
    for name in sorted({group_of(new[i]) for i in ids}):
        K = [i for i in ids if group_of(new[i]) == name]
        for column, label in (("prod", "keyboard"), ("gen", "generation")):
            gains = [i for i in K if hit(new[i], column) and not hit(base[i], column)]
            losses = [i for i in K if hit(base[i], column) and not hit(new[i], column)]
            out[f"{name} {label}"] = {
                "n": len(K),
                "base_top1": sum(hit(base[i], column) for i in K) / len(K),
                "new_top1": sum(hit(new[i], column) for i in K) / len(K),
                "gains": len(gains), "losses": len(losses),
                "p": mcnemar(len(gains), len(losses)),
                "lost_ids": losses[:40],
            }
    return out


def report(args):
    rows, expected = load(args.run)
    name = os.path.basename(os.path.normpath(args.run))
    lines = [f"# {name}", ""]
    if len(rows) != expected:
        lines.append(f"**Incomplete: {len(rows)} of {expected} cases.** A shard failed; see log_*.txt.")
        lines.append("")
    summary = summarize(rows)
    lines += ["| group | n | keyboard top1 | keyboard top3 | generation top1 | gen p50 | gen p95 |",
              "| --- | --: | --: | --: | --: | --: | --: |"]
    for group, s in summary.items():
        lines.append(f"| {group} | {s['n']} | {s['keyboard_top1']:.1%} | {s['keyboard_top3']:.1%} | "
                     f"{s['generation_top1']:.1%} | {s['gen_ms_p50']:.0f} ms | {s['gen_ms_p95']:.0f} ms |")
    result = {"run": name, "cases": expected, "finished": len(rows), "summary": summary}
    if args.base:
        base, _ = load(args.base)
        diff = compare(base, rows)
        result["base"] = os.path.basename(os.path.normpath(args.base))
        result["compare"] = diff
        lines += ["", f"## Against {result['base']} (top 1, exact McNemar)", "",
                  "| group | n | base | new | +/- | p |", "| --- | --: | --: | --: | --: | --: |"]
        for group, d in diff.items():
            lines.append(f"| {group} | {d['n']} | {d['base_top1']:.1%} | {d['new_top1']:.1%} | "
                         f"+{d['gains']}/-{d['losses']} | {d['p']:.3f} |")
        lost = {g: d["lost_ids"] for g, d in diff.items() if d["lost_ids"] and g.endswith("keyboard")}
        if lost:
            lines += ["", "Lost case ids (keyboard, first 40):"]
            lines += [f"- {g}: {' '.join(ids)}" for g, ids in lost.items()]
    text = "\n".join(lines) + "\n"
    open(os.path.join(args.run, "report.md"), "w").write(text)
    json.dump(result, open(os.path.join(args.run, "report.json"), "w"), indent=1)
    print(text, end="")


def estimate(args):
    per_phone = math.ceil(args.cases / args.devices)
    print(math.ceil((SETUP_SECONDS + per_phone * SECONDS_PER_CASE) / 60))


parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
sub = parser.add_subparsers(dest="command", required=True)
r = sub.add_parser("report")
r.add_argument("run")
r.add_argument("--base")
e = sub.add_parser("estimate")
e.add_argument("cases", type=int)
e.add_argument("devices", type=int)
args = parser.parse_args()
{"report": report, "estimate": estimate}[args.command](args)
