#!/usr/bin/env python3
"""Pull and summarise per-key timing from the keyboard on a phone.

Dev builds (Scripts/install_device.sh) record one JSON line per key once
About > Diagnostics > Key Timing is on (KeyTimingRecorder.swift). Lines hold
durations, counts and the layout only, never typed text.

  Scripts/key_timing.py --pull [--device UDID]   copy the lines off the phone, then report
  Scripts/key_timing.py [--dir DIR]              report lines already pulled
  Scripts/key_timing.py --clear [--device UDID]  delete the lines on the phone
  Scripts/key_timing.py --replay [--layouts fullPinyin,nineKey,romaji] [--cadences 120,60] [--cold]
                                                 the keyboard types the corpus itself, then report

Replay needs the phone unlocked with Vime as its current keyboard. The app
opens a host field (--key-timing-replay), the keyboard types
Scripts/key_timing_corpus.tsv (romaji: Scripts/key_timing_corpus_ja.tsv) by
running its own keys at each cadence, and the
app restores the layout and timing settings afterwards. --cold ends the
keyboard's process before each run, so its first keys start cold.

Each key runs from its input reaching the session (typedAt) to its candidates
being choosable (interactive_ms) and to the next frame (on_screen_ms).
touch_to_input_ms comes before typedAt. Chinese splits into rime_ms (input to
Rime's list) and model_wait_ms (waiting for the model); Japanese reports
convert_ms and model_score_ms. Keys are "cold" in their process's first 10 s
or as the first two keys of a showing.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

GROUP = "group.com.Voltline.Vime"
SOURCE = "Library/Caches/KeyTiming"
DEFAULT_DIR = Path(tempfile.gettempdir()) / "vime-key-timing"
DEFAULT_DEVICE = os.environ.get("VIME_DEVICE", "00008140-0005158A2082201C")
SEGMENTS = ["touch_to_input_ms", "input_to_marked_ms", "rime_ms", "rime_queue_ms", "queue_lookup_ms", "queue_schema_switch_ms",
            "queue_continuation_ms", "rime_run_ms", "rime_hop_ms", "rime_main_ms", "round_preparation_ms", "model_wait_ms", "scoring_queue_ms",
            "model_generation_ms", "model_correction_ms", "rime_lookup_parallel_ms", "convert_ms",
            "model_score_ms", "publish_ms", "interactive_ms", "frame_ms", "on_screen_ms"]
# Parts that add up to interactive_ms for a Chinese key, for the slow-key breakdown.
# ui_update_ms runs inside publish_ms, so it is not a separate part.
ZH_PARTS = ["rime_queue_ms", "rime_run_ms", "rime_hop_ms", "rime_main_ms", "model_wait_ms", "publish_ms"]


def devicectl(*args):
    return subprocess.run(["xcrun", "devicectl", "device", *args], capture_output=True, text=True)


def pull(device, destination):
    destination.mkdir(parents=True, exist_ok=True)
    result = devicectl("copy", "from", "--device", device, "--domain-type", "appGroupDataContainer",
                       "--domain-identifier", GROUP, "--source", SOURCE, "--destination", str(destination))
    if result.returncode != 0:
        sys.exit("Could not copy from the phone:\n" + (result.stderr or result.stdout))


def clear(device):
    # Never copy a folder with --remove-existing-content into the App Group:
    # on 2026-12-19 that wiped the whole group container (learned words, user
    # dictionaries, settings), not just the destination folder. Empty each
    # timing file in place instead, one file at a time.
    names = [line.split()[0] for line in phone_files(device).splitlines()
             if line.split() and line.split()[0].startswith(SOURCE + "/") and line.split()[0].endswith((".jsonl", ".json"))]
    with tempfile.NamedTemporaryFile("w", suffix=".jsonl", delete=False) as handle:
        empty = handle.name
    try:
        for name in names:
            result = devicectl("copy", "to", "--device", device, "--domain-type", "appGroupDataContainer",
                               "--domain-identifier", GROUP, "--source", empty, "--destination", name)
            if result.returncode != 0:
                sys.exit("Could not empty " + name + ":\n" + (result.stderr or result.stdout))
    finally:
        os.unlink(empty)
    print(f"Emptied {len(names)} files in {SOURCE}")


BUNDLE = "com.Voltline.Vime"
CORPUS = Path(__file__).with_name("key_timing_corpus.tsv")
JAPANESE_CORPUS = Path(__file__).with_name("key_timing_corpus_ja.tsv")
NINE_KEY = {letter: str(digit) for digit, letters in
            zip(range(2, 10), ["abc", "def", "ghi", "jkl", "mno", "pqrs", "tuv", "wxyz"]) for letter in letters}


def corpus(path=CORPUS):
    lines = [line.split("\t") for line in path.read_text().splitlines() if line and not line.startswith("#")]
    return [pinyin.strip() for _, pinyin in lines]


def phone_files(device):
    result = devicectl("info", "files", "--device", device, "--domain-type", "appGroupDataContainer",
                       "--domain-identifier", GROUP, "--subdirectory", SOURCE)
    return result.stdout if result.returncode == 0 else ""


def end_keyboard_process(device):
    with tempfile.NamedTemporaryFile(suffix=".json") as out:
        devicectl("info", "processes", "--device", device, "--json-output", out.name)
        try:
            processes = json.load(open(out.name))["result"]["runningProcesses"]
        except (OSError, ValueError, KeyError):
            return
    for process in processes:
        if "VimeKeyboard.appex" in process.get("executable", ""):
            devicectl("process", "terminate", "--device", device, "--pid", str(process["processIdentifier"]))


def replay(device, layouts, cadences, cold, pause_ms=400, corpus_path=CORPUS, context=None):
    sentences = corpus(corpus_path)
    japanese = corpus(JAPANESE_CORPUS)
    stamp = time.strftime("%m%d%H%M")
    run_ids = []
    for layout in layouts:
        if layout == "romaji":
            typed = japanese
        else:
            typed = [s if layout != "nineKey" else "".join(NINE_KEY[c] for c in s) for s in sentences]
        for cadence in cadences:
            run_id = f"{stamp}-{layout}-{cadence}" + ("-cold" if cold else "")
            request = {"run_id": run_id, "layout": layout, "cadence_ms": cadence, "pause_ms": pause_ms,
                       "sentences": typed}
            if context:
                request["context"] = context
            with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
                json.dump(request, handle)
            result = devicectl("copy", "to", "--device", device, "--domain-type", "appGroupDataContainer",
                               "--domain-identifier", GROUP, "--source", handle.name,
                               "--destination", f"{SOURCE}/replay-request.json")
            os.unlink(handle.name)
            if result.returncode != 0:
                sys.exit("Could not copy the request:\n" + (result.stderr or result.stdout))
            if cold:
                end_keyboard_process(device)
            result = devicectl("process", "launch", "--device", device, "--terminate-existing", BUNDLE,
                               "--key-timing-replay")
            if result.returncode != 0:
                sys.exit("Could not launch the app (is the phone unlocked?):\n" + (result.stderr or result.stdout))
            keys = sum(len(s) + 1 for s in typed)
            budget = keys * cadence / 1000 + len(typed) * (pause_ms / 1000 + 0.6) + 60
            print(f"{run_id}: {keys} keys, up to {budget:.0f} s", flush=True)
            deadline = time.time() + budget
            while f"replay-done-{run_id}.json" not in phone_files(device):
                if time.time() > deadline:
                    sys.exit(f"{run_id} did not finish: is Vime the current keyboard?")
                time.sleep(5)
            done = Path(tempfile.mkdtemp()) / "done.json"
            devicectl("copy", "from", "--device", device, "--domain-type", "appGroupDataContainer",
                      "--domain-identifier", GROUP, "--source", f"{SOURCE}/replay-done-{run_id}.json",
                      "--destination", str(done))
            if done.exists():
                print(f"  {run_id}: {json.loads(done.read_text())}")
            run_ids.append(run_id)
            time.sleep(3)
    return run_ids


def load(directory):
    rows = []
    for path in sorted(directory.rglob("keys-*.jsonl")):
        for line in path.read_text().splitlines():
            if line.strip():
                try:
                    rows.append(derive(json.loads(line)))
                except json.JSONDecodeError:
                    pass
    return rows


def percentile(values, fraction):
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(round((len(ordered) - 1) * fraction)))]


def derive(row):
    """frame_ms: from choosable to the next frame on screen."""
    if "on_screen_ms" in row and "interactive_ms" in row:
        row["frame_ms"] = round(row["on_screen_ms"] - row["interactive_ms"], 1)
    return row


def is_cold(row):
    return row.get("process_age_s", 1e9) < 10 or row.get("key_in_showing", 99) <= 2


def table(title, rows):
    if not rows:
        return
    print(f"\n{title} · {len(rows)} keys")
    print(f"  {'segment':<20}{'n':>6}{'p50':>9}{'p95':>9}{'p99':>9}{'max':>9}")
    for segment in SEGMENTS:
        values = [row[segment] for row in rows if isinstance(row.get(segment), (int, float)) and row[segment] >= 0]
        if values:
            print(f"  {segment:<20}{len(values):>6}{percentile(values, .5):>9.1f}{percentile(values, .95):>9.1f}"
                  f"{percentile(values, .99):>9.1f}{max(values):>9.1f}")
    used = [row for row in rows if "model_wait_ms" in row or "model_score_ms" in row]
    if used:
        share = sum(1 for row in used if row.get("model_used")) / len(used)
        print(f"  model scores used on time: {share:.0%} of {len(used)} keys that waited for the model")


def slow_breakdown(rows):
    """For Chinese keys in the slowest 5 %, where their interactive time went."""
    zh = [row for row in rows if "rime_ms" in row and "interactive_ms" in row]
    if len(zh) < 20:
        return
    cutoff = percentile([row["interactive_ms"] for row in zh], .95)
    slow = [row for row in zh if row["interactive_ms"] >= cutoff]
    print(f"\nChinese keys at or above p95 interactive ({cutoff:.1f} ms) · {len(slow)} keys, mean ms")
    for part in ZH_PARTS:
        values = [row.get(part, 0) for row in slow]
        print(f"  {part:<20}{sum(values) / len(values):>9.1f}")
    rest = [row["interactive_ms"] - sum(row.get(part, 0) for part in ZH_PARTS) for row in slow]
    print(f"  {'other':<20}{sum(rest) / len(rest):>9.1f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pull", action="store_true", help="copy the lines off the phone first")
    parser.add_argument("--clear", action="store_true", help="delete the lines on the phone")
    parser.add_argument("--device", default=DEFAULT_DEVICE)
    parser.add_argument("--dir", type=Path, default=DEFAULT_DIR)
    parser.add_argument("--replay", action="store_true", help="have the keyboard type the corpus, then report")
    parser.add_argument("--layouts", default="fullPinyin,nineKey")
    parser.add_argument("--cadences", default="120,60", help="ms between keys, one run each")
    parser.add_argument("--cold", action="store_true", help="end the keyboard process before each run")
    parser.add_argument("--corpus", type=Path, default=CORPUS, help="Chinese text and its keys, tab separated")
    parser.add_argument("--context", help="text already in the field, for keys typed after some")
    parser.add_argument("--run", help="report only runs whose id starts with this")
    args = parser.parse_args()
    runs = None
    if args.replay:
        runs = replay(args.device, args.layouts.split(","), [int(c) for c in args.cadences.split(",")], args.cold,
                      corpus_path=args.corpus, context=args.context)
        args.pull = True
    if args.clear:
        clear(args.device)
        return
    if args.pull:
        pull(args.device, args.dir)
    rows = load(args.dir)
    skipped = [row for row in rows if "skipped" in row and (runs is None or row.get("run_id") in runs)]
    if skipped:
        from collections import Counter
        print("not measured:", dict(Counter(row["skipped"] for row in skipped)))
        for reason in sorted({row["skipped"] for row in skipped if "waited_ms" in row}):
            waited = sorted(row["waited_ms"] for row in skipped if row["skipped"] == reason and "waited_ms" in row)
            print(f"  {reason}: waited p50 {waited[len(waited) // 2]:.1f} ms, max {waited[-1]:.1f} ms before the next key")
    rows = [row for row in rows if "skipped" not in row]
    if runs is not None:
        rows = [row for row in rows if row.get("run_id") in runs]
    elif args.run:
        rows = [row for row in rows if str(row.get("run_id", "")).startswith(args.run)]
    if not rows:
        sys.exit(f"No key timing lines in {args.dir}")
    print(f"{len(rows)} keys from {args.dir}")
    def label(row):
        return row.get("layout", "?") + (f" · {row['cadence_ms']} ms" if "cadence_ms" in row else " · by hand")
    letters = sum(len(s) for s in corpus(args.corpus))
    for run in sorted({row["run_id"] for row in rows if "run_id" in row}):
        group = [row for row in rows if row.get("run_id") == run]
        used = sum(1 for row in group if row.get("model_used"))
        print(f"{run}: model stepped in on {used} of {letters} letter keys ({used / letters:.0%}); "
              f"{len(group)} reached the screen, {letters - len(group)} were superseded or skipped")
    for run in sorted({row["run_id"] for row in rows if "run_id" in row}):
        group = [row for row in rows if row.get("run_id") == run and not row.get("model_used")]
        reasons = {}
        for row in group:
            reasons[row.get("model_skip", "waited, not used")] = reasons.get(row.get("model_skip", "waited, not used"), 0) + 1
        print(f"{run}: keys without the model by reason: " + ", ".join(
            f"{reason} {count}" for reason, count in sorted(reasons.items(), key=lambda item: -item[1])))
    print()
    for name in sorted({label(row) for row in rows}):
        group = [row for row in rows if label(row) == name]
        table(f"{name} · warm", [row for row in group if not is_cold(row)])
        table(f"{name} · cold", [row for row in group if is_cold(row)])
    slow_breakdown([row for row in rows if not is_cold(row)])


if __name__ == "__main__":
    main()
