#!/bin/bash
# Chinese input evals as named presets, on physical iPhones. See Docs/Process/Evaluation.md.
#
#   Scripts/eval.sh PRESET LABEL [--base LABEL] [--tuning K=V,...]
#                   [--variants NAME=K=V,...;NAME=... | --variants-file FILE]
#                   [--record top=N,generated=N,pool=BOOL] [--limit N] [--resume]
#                   [--no-build] [--sim | --mac] [--yes]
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
# same preset, case by case, with exact McNemar p values. --tuning sets the
# generation and correction tuning (keys in Vime/Testing/ZhEvalRunner.swift);
# --limit N takes the first N cases only, as a probe before a long run.
#
# --variants runs several settings from one build: every case once per
# variant on the same phone, the order alternating between cases, e.g.
#   --variants "base=;wide=generation.leadMargin=4,search.beam=24"
#   --variants "on=knobs.zh.newGate=1;off="
# A setting is group.field=value. Groups: generation, correction, search,
# spelling, session (window, languageModel, traditional, fuzzy, ...) and
# knobs (EvalKnobs, for new code paths); the older short keys (lambda,
# margin, c_swap, ...) still work. --variants-file takes the same as JSON.
# Every run saves the shipped value of every field and every knob the build
# read to LABEL/knobs.json. Each variant gets a report under
# LABEL/variants/NAME, and every variant after the first is compared with
# the first. Code that no field or knob covers needs its own build.
# --resume continues an interrupted run with the same LABEL: the results
# already received are kept.
#
# The run uses the eval client: the Vime app built with the VIME_EVAL
# condition. eval_client.py serves the cases from this Mac over the local
# network (port VIME_EVAL_PORT, default 8765, at the Wi-Fi address or
# VIME_EVAL_HOST), launches the client with devicectl (simctl for --sim),
# and receives each result as it is done. Phones must be on the Mac's
# network; the first run asks on the phone for local network access.
# Progress with running top-1 rates prints every 30 s, and a shard that fails
# or stalls is reported at once. The client never ships: archives refuse the
# condition, and validate_app_resources.py rejects any build setting with it.
#
# Every phone and simulator is leased through simlease for the run
# (Scripts/lease.sh): a run stops at once when another session holds one,
# and a locked phone is reported before the build. After a run of 30 min or
# more the phones rest for VIME_EVAL_COOLDOWN (default 20m), so a hot phone
# is not used straight away; a later run that names it waits for the rest.
#
# The client is the whole Vime app with the same bundle ID, so it replaces
# whatever build the phone had (and the app shows only the eval status page).
# It carries VIME_DEVICE_BUILD like install_device.sh builds, so the keyboard
# looks the same; reinstall with install_device.sh to get the app back.
#
# --mac runs headless on this Mac, no phone: the pinned engine, which
# prepare_engine.sh fetches when it is missing, builds its tests with VIME_EVAL
# into its .build/eval, and VIME_EVAL_MAC_SHARDS (default 4) test processes run the
# same eval entry the phone runs, on the app's Shared/Resources. Set
# VIME_ENGINE_DIR to an engine checkout to measure a branch before the app pins
# it; the script warns when that is not the pinned commit. Use it for what the engine
# outputs (rankings, corrections, accuracy); timing questions stay on phones.
#
# Only results from phones count for timing. --sim runs on one leased simulator to check
# that the pipeline works; its numbers are not comparable (generation there
# takes about 330 ms at p50, longer than the 300 ms window).
#
# The cases come from the private corpus at $VIME_EVAL_CORPUS (default
# ~/Documents/new_benchmark). Nothing from it may enter the repository; the
# reports hold counts, rates and case ids only. The eval itself needs the
# local, uncommitted helper Scripts/local_zh_eval.py, which knows the corpus
# layout.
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
base=""; tuning=""; variants=""; variants_file=""; record=""; limit=""; build=1; sim=0; mac=0; yes=0; resume=0
while [ $# -gt 0 ]; do
    case $1 in
        --base) base=$2; shift 2 ;;
        --tuning) tuning=$2; shift 2 ;;
        --variants) variants=$2; shift 2 ;;
        --variants-file) variants_file=$(cd "$(dirname "$2")" && pwd)/$(basename "$2"); shift 2 ;;
        --record) record=$2; shift 2 ;;
        --resume) resume=1; shift ;;
        --limit) limit=$2; shift 2 ;;
        --no-build) build=0; shift ;;
        --sim) sim=1; shift ;;
        --mac) mac=1; shift ;;
        --yes) yes=1; shift ;;
        *) echo "Unknown option $1" >&2; exit 2 ;;
    esac
done
window=0.3
[ "$sim" = 0 ] || [ "$mac" = 0 ] || { echo "Pass --sim or --mac, not both" >&2; exit 2; }
n_specs=$(( (${#tuning} > 0) + (${#variants} > 0) + (${#variants_file} > 0) ))
[ "$n_specs" -le 1 ] || { echo "Pass one of --tuning, --variants and --variants-file" >&2; exit 2; }
[ -z "$tuning" ] || variants="default=$tuning"
[ -f Scripts/local_zh_eval.py ] || { echo "Missing local helper Scripts/local_zh_eval.py (uncommitted; it lives in the main checkout)" >&2; exit 2; }
if [ -n "$variants_file" ]; then
    variant_count=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$variants_file")
else
    variant_count=$(python3 -c 'import sys; print(max(1, len([p for p in sys.argv[1].split(";") if p])))' "$variants")
fi
[ -d "$corpus" ] || { echo "No corpus at $corpus; set VIME_EVAL_CORPUS" >&2; exit 2; }
if [ -n "$base" ] && [ ! -f "$runs/$base/cases.json" ]; then echo "No base run $runs/$base" >&2; exit 2; fi
run=$runs/$label
if [ "$resume" = 1 ]; then
    [ -f "$run/cases.json" ] || { echo "Nothing to resume at $run" >&2; exit 2; }
else
    if [ -e "$run" ] && [ "$yes" = 0 ]; then echo "$run exists; pick a new label or pass --yes to replace it" >&2; exit 2; fi
    rm -rf "$run"; mkdir -p "$run"
fi

# Cases. The corpus layout is known only to the local helper and this block.
[ "$resume" = 1 ] || case $preset in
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
if [ -n "$limit" ] && [ "$resume" = 0 ]; then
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
. Scripts/lease.sh
started=""
cleanup() {
    local rest=()
    if [ "$sim" = 0 ] && [ -n "$started" ] && [ $(( $(date +%s) - started )) -ge 1800 ]; then
        rest=(--cooldown "${VIME_EVAL_COOLDOWN:-20m}")
        echo "phones rest for ${VIME_EVAL_COOLDOWN:-20m} (simlease devices shows how long is left)" >&2
    fi
    lease_release_all ${rest[@]+"${rest[@]}"}
}
trap cleanup EXIT
purpose="eval $preset $label"
if [ "$mac" = 1 ]; then
    devices=()
    for (( i = 1; i <= ${VIME_EVAL_MAC_SHARDS:-4}; i++ )); do devices+=("mac$i"); done
elif [ "$sim" = 1 ]; then
    echo "SIMULATOR RUN: checks the pipeline only. Do not quote these numbers." >&2
    derived=$dd/Vime-eval-sim
    lease_status=0
    if [ -n "${VIME_SIMULATOR:-}" ]; then
        devices=("$VIME_SIMULATOR")
        lease_acquire leased --agent eval.sh --ttl 4h --purpose "$purpose" --force --no-wait \
            --udid "$(lease_resolve "$VIME_SIMULATOR")" || lease_status=$?
    elif lease_enabled; then
        lease_acquire leased --agent eval.sh --ttl 4h --purpose "$purpose" || lease_status=$?
        devices=("$leased")
    else
        leased=$(simlease acquire --agent eval.sh --pid $$ --ttl 4h) || lease_status=$?
        lease_udids+=("$leased"); devices=("$leased")
    fi
    [ "$lease_status" = 0 ] || { echo "Cannot lease the simulator: $(lease_why "$lease_status")" >&2; exit 2; }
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
    # Lease each phone; one that rests after a long run is waited for.
    for device in "${devices[@]}"; do
        lease_status=0
        lease_acquire leased --agent eval.sh --device-kind device --ttl 12h --purpose "$purpose" \
            --udid "$(lease_resolve "$device")" --require-unlocked --wait 40m || lease_status=$?
        [ "$lease_status" = 0 ] || { echo "Cannot lease phone $device: $(lease_why "$lease_status")" >&2; exit 2; }
    done
fi
per=$(( (total + ${#devices[@]} - 1) / ${#devices[@]} ))
echo "eval $preset -> $run: $total cases x $variant_count variant(s) on ${#devices[@]} device(s), about $(python3 Scripts/eval_report.py estimate $(( total * variant_count )) "${#devices[@]}") min plus build" >&2

if [ "$mac" = 1 ]; then
    if [ -n "${VIME_ENGINE_DIR:-}" ]; then
        engine=$(cd "$VIME_ENGINE_DIR" && pwd -P)
    else
        Scripts/prepare_engine.sh >&2
        engine=$(cd Packages/VimeEngine && pwd -P)
    fi
    pinned=$(python3 Scripts/engine_pin.py | awk '{print $2}')
    head=$(git -C "$engine" rev-parse HEAD)
    [ "$head" = "$pinned" ] || echo "note: the engine at $engine is $(git -C "$engine" log --oneline -1 HEAD), not the pinned ${pinned:0:7}" >&2
    [ -z "$(git -C "$engine" status --porcelain --untracked-files=no)" ] || echo "note: the engine at $engine has uncommitted changes" >&2
    if [ "$build" = 1 ]; then
        echo "building the engine tests (release + VIME_EVAL) in $engine/.build/eval ..." >&2
        (cd "$engine" && swift build --build-tests -c release -Xswiftc -DVIME_EVAL -Xswiftc -enable-testing \
            --build-path .build/eval) > "$run/build.log" 2>&1 \
            || { grep -E "error:" "$run/build.log" | head -20 >&2; echo "Build failed; see $run/build.log" >&2; exit 1; }
    fi
    xctest=$engine/.build/eval/release/VimeCoreTests.xctest
    [ -d "$xctest" ] || { echo "No engine tests at $xctest; run without --no-build" >&2; exit 2; }
    printf '%s\n' "$head" > "$run/engine.txt"
else
if [ "$sim" = 1 ]; then
    xcrun simctl bootstatus "${devices[0]}" -b > /dev/null
    destination="platform=iOS Simulator,id=${devices[0]}"; products=Release-iphonesimulator
    # Rime's bundled boost builds for arm64 only.
    archs=(ARCHS=arm64 ONLY_ACTIVE_ARCH=YES)
else
    destination=generic/platform=iOS; products=Release-iphoneos; archs=()
fi
app="$derived/Build/Products/$products/Vime.app"
if [ "$build" = 1 ]; then
    echo "building the eval client (Release + VIME_EVAL) in $derived ..." >&2
    xcodebuild build -project Vime.xcodeproj -scheme Vime -configuration Release \
        'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) VIME_EVAL VIME_DEVICE_BUILD' ${archs[@]+"${archs[@]}"} \
        'INFOPLIST_KEY_NSLocalNetworkUsageDescription=The eval client fetches its cases from the Mac running eval.sh.' \
        -destination "$destination" -derivedDataPath "$derived" -allowProvisioningUpdates -quiet \
        COMPILATION_CACHE_ENABLE_CACHING=YES CLANG_ENABLE_COMPILE_CACHE=YES SWIFT_ENABLE_COMPILE_CACHE=YES \
        "COMPILATION_CACHE_CAS_PATH=$dd/CompilationCache.noindex" > "$run/build.log" 2>&1 \
        || { grep -E "error:" "$run/build.log" | head -20 >&2; echo "Build failed; see $run/build.log" >&2; exit 1; }
fi
[ -d "$app" ] || { echo "No eval client at $app; run without --no-build" >&2; exit 2; }
strings -a "$app/Vime" | grep -c ZhEvalRunner > /dev/null || { echo "$app was not built as the eval client; run without --no-build" >&2; exit 2; }

# Install. The client fetches its cases from the Mac over the local network.
for device in "${devices[@]}"; do
    if [ "$sim" = 1 ]; then
        xcrun simctl install "$device" "$app" > "$run/install.log" 2>&1 \
            || { echo "Install failed on $device; see $run/install.log" >&2; exit 1; }
    else
        xcrun devicectl device install app --device "$device" "$app" > "$run/install.log" 2>&1 \
            || { echo "Install failed on $device; see $run/install.log" >&2; exit 1; }
    fi
done
fi

started=$(date +%s)
status=0
flags=()
[ "$resume" = 0 ] || flags+=(--resume)
[ "$sim" = 0 ] || flags+=(--sim)
[ "$mac" = 0 ] || flags+=(--mac "$xctest" --resources "$PWD/Shared/Resources")
python3 Scripts/eval_client.py "$run" "${devices[@]}" --per "$per" --total "$total" \
    --variants "$variants" ${variants_file:+--variants-file "$variants_file"} --record "$record" \
    --window "$window" ${flags[@]+"${flags[@]}"} || status=1
echo "ran in $(( ($(date +%s) - started + 59) / 60 )) min" >&2
[ "$status" = 0 ] || echo "A shard failed; see $run/log_*.txt" >&2
names=$(python3 -c 'import json,sys; print(" ".join(v["name"] for v in json.load(open(sys.argv[1]))))' "$run/variants.json" 2>/dev/null || true)
if [ -z "$names" ] || [ "$names" = default ]; then
    python3 Scripts/eval_report.py report "$run" ${base:+--base "$runs/$base"}
else
    first=""
    for name in $names; do
        printf '## variant %s\n\n' "$name"
        if [ -z "$first" ]; then
            first=$name
            python3 Scripts/eval_report.py report "$run/variants/$name" ${base:+--base "$runs/$base"}
        else
            python3 Scripts/eval_report.py report "$run/variants/$name" --base "$run/variants/$first"
        fi
        echo
    done
fi
exit "$status"
