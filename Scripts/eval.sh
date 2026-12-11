#!/bin/bash
# Chinese input evals as named presets, on physical iPhones. See Docs/Process/Evaluation.md.
#
#   Scripts/eval.sh PRESET LABEL [--base LABEL] [--tuning K=V,...] [--limit N]
#                   [--no-build] [--sim] [--yes]
#   Scripts/eval.sh --list                 presets, case counts and estimated time
#
# Presets (cases, phones, generation window):
#   smoke     25 sentences x full/abbreviated = 50 cases, 1 phone, 300 ms   (~3 min)
#   ab-full   774 sentences x full/abbreviated = 1548 cases, 2 phones, 300 ms (~23 min)
#   holdout   410 fresh sentences x full/abbreviated = 820 cases, 2 phones, 300 ms
#   typo      774 sentences x 4 typo kinds = 3096 cases, 2 phones, 300 ms     (~43 min)
#   typo-quick  every 5th typo sentence x 4 kinds = 616 cases, 1 phone, 300 ms (~17 min)
#   bopomofo-typo  the holdout sentences on 注音 with one slip each, a neighbouring key or
#             two keys swapped = 820 cases, 1 phone (~23 min)
#   fuzzy     all fuzzy sounds on: 305 holdout sentences typed flat (zh->z, ang->an where that
#             still spells), 205 typed as written = 510 cases, 1 phone (~14 min)
#   bopomofo  the holdout sentences on the 注音 keyboard, toneless, plus those whose last
#             character starts with an initial typed up to it = 713 cases, 1 phone (~20 min)
#
# LABEL names the run; results go to $VIME_EVAL_RUNS/LABEL (default
# ~/Documents/new_benchmark/runs, outside the repository) and the report is
# printed and saved there. --base LABEL compares with an earlier run of the
# same preset, case by case, with exact McNemar p values. --tuning passes
# ZHEVAL_TUNING to the test; --limit N takes the first N cases only, as a
# probe before a long run.
#
# Only results from phones count. --sim runs on one leased simulator to check
# that the pipeline works; its numbers are not comparable (generation there
# takes about 330 ms at p50, longer than the 300 ms window).
#
# The cases come from the private corpus at $VIME_EVAL_CORPUS (default
# ~/Documents/new_benchmark). Nothing from it may enter the repository; the
# reports hold counts, rates and case ids only. The eval itself needs the
# local, uncommitted harness: Tests/UIKit/Chinese/LocalZhGenerationEvalTests.swift
# and Scripts/local_zh_eval.py.
#
# VIME_EVAL_DEVICES: space-separated phone UDIDs, in a fixed order so two runs
# give each phone the same shard. Without it, the connected iPhones sorted by
# name. The build goes to DerivedData/Vime-eval-device (Vime-eval-sim for --sim).
set -euo pipefail
cd "$(dirname "$0")/.."

corpus=${VIME_EVAL_CORPUS:-$HOME/Documents/new_benchmark}
runs=${VIME_EVAL_RUNS:-$corpus/runs}
dd=$HOME/Library/Developer/Xcode/DerivedData

preset_info() {  # cases phones
    case $1 in
        smoke) echo "50 1" ;;
        ab-full) echo "1548 2" ;;
        holdout) echo "820 2" ;;
        typo) echo "3096 2" ;;
        typo-quick) echo "616 1" ;;
        bopomofo) echo "713 1" ;;
        fuzzy) echo "510 1" ;;
        bopomofo-typo) echo "820 1" ;;
        *) return 1 ;;
    esac
}

if [ "${1:-}" = --list ]; then
    for p in smoke ab-full holdout typo typo-quick bopomofo bopomofo-typo fuzzy; do
        read -r cases phones <<< "$(preset_info $p)"
        printf '%-10s %5s cases on %s phone(s), about %s min\n' $p $cases $phones \
            "$(python3 Scripts/eval_report.py estimate $cases $phones)"
    done
    exit 0
fi

preset=${1:?usage: eval.sh PRESET LABEL [options]; eval.sh --list}
label=${2:?usage: eval.sh PRESET LABEL [options]}
shift 2
preset_info "$preset" > /dev/null || { echo "Unknown preset $preset; see eval.sh --list" >&2; exit 2; }
# The run folder is deleted and rebuilt: a label must name one folder inside
# $runs, never ".." or a path (the corpus sits right above the runs).
[[ $label =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "Label must be letters, digits, . _ - (got: $label)" >&2; exit 2; }
base=""; tuning=""; limit=""; build=1; sim=0; yes=0
while [ $# -gt 0 ]; do
    case $1 in
        --base) base=$2; shift 2 ;;
        --tuning) tuning=$2; shift 2 ;;
        --limit) limit=$2; shift 2 ;;
        --no-build) build=0; shift ;;
        --sim) sim=1; shift ;;
        --yes) yes=1; shift ;;
        *) echo "Unknown option $1" >&2; exit 2 ;;
    esac
done
window=0.3

for local_file in Tests/UIKit/Chinese/LocalZhGenerationEvalTests.swift Scripts/local_zh_eval.py; do
    [ -f "$local_file" ] || { echo "Missing local harness $local_file (uncommitted; it lives in the main checkout)" >&2; exit 2; }
done
[ -d "$corpus" ] || { echo "No corpus at $corpus; set VIME_EVAL_CORPUS" >&2; exit 2; }
if [ -n "$base" ] && [ ! -f "$runs/$base/cases.json" ]; then echo "No base run $runs/$base" >&2; exit 2; fi
run=$runs/$label
if [ -e "$run" ] && [ "$yes" = 0 ]; then echo "$run exists; pick a new label or pass --yes to replace it" >&2; exit 2; fi
rm -rf "$run"; mkdir -p "$run"

# Cases. The corpus layout is known only to the local helper and this block.
case $preset in
    smoke) python3 Scripts/local_zh_eval.py cases "$run" --corpus batch1 --limit 25 > /dev/null ;;
    ab-full) python3 Scripts/local_zh_eval.py cases "$run" --corpus batch1 > /dev/null ;;
    holdout) python3 Scripts/local_zh_eval.py cases "$run" --corpus batch2 > /dev/null ;;
    bopomofo) python3 Scripts/local_zh_eval.py cases "$run" --corpus batch2 --layout bopomofo > /dev/null ;;
    bopomofo-typo) python3 Scripts/local_zh_eval.py cases "$run" --corpus batch2 --layout bopomofo-typo > /dev/null ;;
    fuzzy) python3 Scripts/local_zh_eval.py cases "$run" --corpus batch2 --layout fuzzy > /dev/null ;;
    typo|typo-quick) python3 - "$corpus/typo/cases_batch1.json" "$corpus/typo/cases_swap_omit_batch1.json" "$run/cases.json" "$preset" <<'PY'
import json, sys
cases = json.load(open(sys.argv[1])) + json.load(open(sys.argv[2]))
if sys.argv[4] == "typo-quick":
    # Every 5th sentence with all four typo kinds: the same ids as the full run, so a
    # full typo run on the same phone can serve as its base.
    cases = [c for c in cases if int(c["id"][1:]) % 5 == 0]
json.dump(cases, open(sys.argv[3], "w"), ensure_ascii=False)
PY
    ;;
esac
if [ -n "$limit" ]; then
    python3 - "$run/cases.json" "$limit" <<'PY'
import json, sys
cases = json.load(open(sys.argv[1]))[: int(sys.argv[2])]
json.dump(cases, open(sys.argv[1], "w"), ensure_ascii=False)
PY
fi
if [ -n "$base" ] && ! cmp -s <(python3 -c 'import json,sys; print(sorted(c["id"] for c in json.load(open(sys.argv[1]))))' "$run/cases.json") \
        <(python3 -c 'import json,sys; print(sorted(c["id"] for c in json.load(open(sys.argv[1]))))' "$runs/$base/cases.json"); then
    echo "warning: $base has other cases; only the shared ones are compared" >&2
fi
total=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$run/cases.json")

# Devices.
lease=""
cleanup() { if [ -n "$lease" ]; then simlease release "$lease" > /dev/null 2>&1 || true; fi; }
trap cleanup EXIT
if [ "$sim" = 1 ]; then
    echo "SIMULATOR RUN: checks the pipeline only. Do not quote these numbers." >&2
    derived=$dd/Vime-eval-sim
    if [ -n "${VIME_SIMULATOR:-}" ]; then devices=("$VIME_SIMULATOR")
    else lease=$(simlease acquire --agent eval.sh --pid $$ --ttl 4h); devices=("$lease"); fi
else
    derived=$dd/Vime-eval-device
    read -r _ phones <<< "$(preset_info "$preset")"
    if [ -n "${VIME_EVAL_DEVICES:-}" ]; then read -ra devices <<< "$VIME_EVAL_DEVICES"
    else
        list=$(mktemp); xcrun devicectl list devices --json-output "$list" > /dev/null
        read -ra devices <<< "$(python3 - "$list" <<'PY'
import json, sys
found = json.load(open(sys.argv[1]))["result"]["devices"]
phones = [d for d in found if d["hardwareProperties"].get("deviceType") == "iPhone"
          and d["hardwareProperties"].get("reality") == "physical"
          and d["connectionProperties"].get("tunnelState") == "connected"]
print(" ".join(d["hardwareProperties"]["udid"] for d in sorted(phones, key=lambda d: d["deviceProperties"]["name"])))
PY
)"
        rm -f "$list"
    fi
    [ ${#devices[@]} -gt 0 ] || { echo "No connected iPhone; set VIME_EVAL_DEVICES" >&2; exit 2; }
    devices=("${devices[@]:0:$phones}")
fi
per=$(( (total + ${#devices[@]} - 1) / ${#devices[@]} ))
echo "eval $preset -> $run: $total cases on ${#devices[@]} device(s), about $(python3 Scripts/eval_report.py estimate "$total" "${#devices[@]}") min plus build" >&2

if [ "$build" = 1 ]; then
    if [ "$sim" = 1 ]; then destination="platform=iOS Simulator,id=${devices[0]}"; else destination=generic/platform=iOS; fi
    echo "building Release for testing in $derived ..." >&2
    xcodebuild build-for-testing -project Vime.xcodeproj -scheme Vime -configuration Release ENABLE_TESTABILITY=YES \
        -destination "$destination" -derivedDataPath "$derived" -allowProvisioningUpdates -quiet \
        COMPILATION_CACHE_ENABLE_CACHING=YES CLANG_ENABLE_COMPILE_CACHE=YES SWIFT_ENABLE_COMPILE_CACHE=YES \
        "COMPILATION_CACHE_CAS_PATH=$dd/CompilationCache.noindex" > "$run/build.log" 2>&1 \
        || { grep -E "error:" "$run/build.log" | head -20 >&2; echo "Build failed; see $run/build.log" >&2; exit 1; }
fi
xctestrun=$(ls -t "$derived"/Build/Products/*.xctestrun | head -1)

if [ "$sim" = 0 ]; then
    # The test host keeps its data container across reinstalls: install, then
    # put the cases where the test reads them.
    app="$derived/Build/Products/Release-iphoneos/Vime.app"
    for device in "${devices[@]}"; do
        xcrun devicectl device install app --device "$device" "$app" > "$run/install.log" 2>&1 \
            || { echo "Install failed on $device; see $run/install.log" >&2; exit 1; }
        xcrun devicectl device copy to --device "$device" --domain-type appDataContainer \
            --domain-identifier com.Voltline.Vime --source "$run/cases.json" \
            --destination "Documents/$label/cases.json" > "$run/copy.log" 2>&1 \
            || { echo "Copy failed on $device; see $run/copy.log" >&2; exit 1; }
    done
    dir="@documents/$label"; platform="platform=iOS"
else
    dir=$run; platform="platform=iOS Simulator"
fi

started=$(date +%s)
pids=()
for i in "${!devices[@]}"; do
    start=$(( i * per ))
    [ $start -lt "$total" ] || break
    TEST_RUNNER_ZHEVAL_DIR=$dir TEST_RUNNER_ZHEVAL_START=$start TEST_RUNNER_ZHEVAL_COUNT=$per \
        TEST_RUNNER_ZHEVAL_GEN_WINDOW=$window TEST_RUNNER_ZHEVAL_TUNING=$tuning \
        xcodebuild test-without-building -xctestrun "$xctestrun" -destination "$platform,id=${devices[$i]}" \
        -derivedDataPath "$derived" \
        -only-testing:VimeKeyboardTests/LocalZhGenerationEvalTests > "$run/log_$start.txt" 2>&1 &
    pids+=($!)
done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done

if [ "$sim" = 0 ]; then
    for i in "${!devices[@]}"; do
        start=$(( i * per ))
        [ $start -lt "$total" ] || break
        xcrun devicectl device copy from --device "${devices[$i]}" --domain-type appDataContainer \
            --domain-identifier com.Voltline.Vime --source "Documents/$label/out_$start.jsonl" \
            --destination "$run/out_$start.jsonl" > /dev/null 2>&1 || { echo "Copy back failed on ${devices[$i]}" >&2; status=1; }
    done
fi
echo "ran in $(( ($(date +%s) - started + 59) / 60 )) min" >&2
[ "$status" = 0 ] || echo "A shard failed; see $run/log_*.txt" >&2
python3 Scripts/eval_report.py report "$run" ${base:+--base "$runs/$base"}
exit "$status"
