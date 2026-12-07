#!/bin/bash
# Lists build folders, simulators and temporary output that can go, with sizes.
# Deletes only with --apply. See Docs/Process/Storage.md.
#
#   Scripts/clean.sh                 list what would be deleted, and the total
#   Scripts/clean.sh --apply         delete it
#   Scripts/clean.sh --days N        "old" means untouched for N days (default 3)
#   Scripts/clean.sh --verbose       also list every path, deleted or kept
#
# Candidates:
#   1. DerivedData/Vime-<hash>       logs and test results of xcodebuild runs
#                                    that gave no -derivedDataPath (mostly
#                                    test-without-building); old after one hour
#   2. DerivedData/Vime-zheval*      eval builds from before Scripts/eval.sh
#   3. simlease clones nobody holds  through `simlease gc --prune-clones`
#      and unavailable simulators    (runtime removed)
#   4. old temporary output          $VIME_TMP (/private/tmp/vime),
#                                    /private/tmp/VimeReview.* and agent session
#                                    temp folders (/private/tmp/claude-<uid>/…)
#   5. Core ML caches of Vime in     com.apple.e5rt.e5bundlecache under the
#      simulator app containers      app's Library/Caches; old after one hour
# Anything touched in the last N days is counted as kept and never deleted,
# so a build or run in progress is safe. Fixed folders (Vime-tests, Vime-device-*,
# Vime-eval-*, Vime-shots, CompilationCache.noindex) are only reported.
set -euo pipefail

apply=0; days=3; verbose=0
while [ $# -gt 0 ]; do
    case $1 in
        --apply) apply=1; shift ;;
        --days) days=$2; shift 2 ;;
        --verbose) verbose=1; shift ;;
        *) echo "Unknown option $1" >&2; exit 2 ;;
    esac
done
dd=$HOME/Library/Developer/Xcode/DerivedData
tmp=${VIME_TMP:-/private/tmp/vime}

total_kb=0
candidates=()
# Kept items of the current section: count, size, and their lines for --verbose.
kept_n=0; kept_kb=0; kept_lines=""
size_kb() { du -sk "$1" 2> /dev/null | cut -f1; }
human() { awk -v kb="$1" 'BEGIN { if (kb >= 1048576) printf "%.1f GB", kb / 1048576; else printf "%.0f MB", kb / 1024 }'; }
# Untouched for this many minutes: nothing in the top two levels changed.
old() { [ -z "$(find "$1" -maxdepth 2 -mmin "-$2" -print -quit 2> /dev/null)" ]; }
consider() {  # path [minutes, default: --days]
    local kb; kb=$(size_kb "$1")
    if old "$1" "${2:-$((days * 1440))}"; then
        candidates+=("$1"); total_kb=$((total_kb + kb))
    else
        kept_n=$((kept_n + 1)); kept_kb=$((kept_kb + kb))
        kept_lines+=$(printf '    keep    %8s  %s' "$(human "$kb")" "$1")$'\n'
    fi
}
section() {  # title, then the candidates added since the mark
    local title=$1 from=$2 kb=0 path
    local count=$(( ${#candidates[@]} - from ))
    for path in ${candidates[@]+"${candidates[@]:$from}"}; do kb=$((kb + $(size_kb "$path"))); done
    printf '%-42s %4d to delete  %8s' "$title" "$count" "$(human "$kb")"
    if [ "$kept_n" -gt 0 ]; then printf '   (%d in use kept, %s)' "$kept_n" "$(human "$kept_kb")"; fi
    printf '\n'
    if [ "$verbose" = 1 ]; then
        for path in ${candidates[@]+"${candidates[@]:$from}"}; do printf '    delete  %8s  %s\n' "$(human "$(size_kb "$path")")" "$path"; done
        printf '%s' "$kept_lines"
    fi
    kept_n=0; kept_kb=0; kept_lines=""
}

echo "Old means untouched for $days days (Vime-<hash> and Core ML caches: one hour)."
mark=${#candidates[@]}
for path in "$dd"/Vime-*; do
    [ -d "$path" ] || continue
    # Only logs and test results, from xcodebuild runs without -derivedDataPath.
    [[ $(basename "$path") =~ ^Vime-[a-z]{28}$ ]] && consider "$path" 60
done
section "DerivedData Vime-<hash>" "$mark"

mark=${#candidates[@]}
for path in "$dd"/Vime-zheval*; do [ -d "$path" ] && consider "$path"; done
section "DerivedData Vime-zheval* (old eval builds)" "$mark"

mark=${#candidates[@]}
for path in "$tmp"/* /private/tmp/VimeReview.*; do [ -e "$path" ] && consider "$path"; done
section "Temporary output (VIME_TMP, VimeReview.*)" "$mark"

# Agent session temp folders (Claude Code keeps one per session and project).
mark=${#candidates[@]}
for path in /private/tmp/claude-"$(id -u)"/*Vime*/* /private/tmp/claude-"$(id -u)"/s/*; do
    [ -d "$path" ] && consider "$path"
done
section "Agent session temp folders" "$mark"

# Core ML compiles each model load into the app's caches on a simulator and
# never prunes them: one test simulator reached 29 GB. Rebuilt on next load.
mark=${#candidates[@]}
for path in "$HOME"/Library/Developer/CoreSimulator/Devices/*/data/Containers/Data/Application/*/Library/Caches/com.Voltline.Vime*/com.apple.e5rt.e5bundlecache; do
    [ -d "$path" ] && consider "$path" 60
done
section "Simulator Core ML caches (Vime)" "$mark"

# Simulators: simlease knows which clones are held.
clones=""
if command -v simlease > /dev/null; then
    clones=$(simlease devices --json 2> /dev/null | python3 -c '
import json, os, subprocess, sys
for d in json.load(sys.stdin)["devices"]:
    if d.get("role") == "clone" and not d.get("leasedBy") and d.get("state") != "Booted":
        path = os.path.expanduser("~/Library/Developer/CoreSimulator/Devices/" + d["udid"])
        kb = subprocess.run(["du", "-sk", path], capture_output=True, text=True).stdout.split("\t")[0] or "0"
        print(d["udid"], kb, d["name"])' || true)
fi
clone_kb=0; clone_count=0
while read -r udid kb name; do
    [ -n "$udid" ] || continue
    clone_kb=$((clone_kb + kb)); clone_count=$((clone_count + 1))
done <<< "$clones"
unavailable=$(xcrun simctl list devices unavailable | grep -c '(' || true)
printf '%-42s %4d to delete  %8s\n' "Idle simlease clones" "$clone_count" "$(human "$clone_kb")"
if [ "$verbose" = 1 ]; then
    while read -r udid kb name; do [ -n "$udid" ] && printf '    delete  %8s  %s (%s)\n' "$(human "$kb")" "$name" "$udid"; done <<< "$clones"
fi
printf '%-42s %4d to delete\n' "Unavailable simulators" "$unavailable"
total_kb=$((total_kb + clone_kb))

echo
echo "Reported only, never deleted:"
for path in "$dd"/Vime-tests* "$dd"/Vime-device-* "$dd"/Vime-eval-* "$dd"/Vime-shots "$dd"/CompilationCache.noindex; do
    [ -d "$path" ] && printf '  %8s  %s\n' "$(human "$(size_kb "$path")")" "$path"
done
others=$(find "$dd" -maxdepth 1 -name 'Vime-*' ! -name 'Vime-tests*' ! -name 'Vime-device-*' ! -name 'Vime-eval-*' \
    ! -name 'Vime-shots' ! -name 'Vime-zheval*' | grep -vE '/Vime-[a-z]{28}$' || true)
if [ -n "$others" ]; then
    echo "  Other Vime build folders (not standard; delete by hand if unused):"
    while read -r path; do printf '  %8s  %s\n' "$(human "$(size_kb "$path")")" "$path"; done <<< "$others"
fi

echo
echo "Total to free: $(human "$total_kb")"
if [ "$apply" = 0 ]; then
    echo "Nothing deleted. Run with --apply to delete the items above (kept ones stay)."
    exit 0
fi
# bash 3.2 under set -u treats an empty array as unset: guard it, as above.
for path in ${candidates[@]+"${candidates[@]}"}; do rm -rf "$path"; done
if [ "$clone_count" -gt 0 ]; then simlease gc --prune-clones --no-slim; fi
if [ "$unavailable" -gt 0 ]; then xcrun simctl delete unavailable; fi
echo "Deleted ${#candidates[@]} folders, $clone_count clones, $unavailable unavailable simulators."
