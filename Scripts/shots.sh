#!/bin/bash
# App Store screenshots: simulators, build, capture, compose. See Docs/Process/Screenshots.md.
#
#   Scripts/shots.sh setup  [DEVICES]        create the shot simulators, add Vime with full access
#   Scripts/shots.sh build                   build VimeExtensionTests for testing (Vime-shots)
#   Scripts/shots.sh capture VERSION [DEVICES] [--languages "ja ko"] [--shots "08 13"] [--force]
#   Scripts/shots.sh compose VERSION --bezels DIR
#   Scripts/shots.sh status VERSION          which raw captures exist, per device and language
#
# DEVICES is a comma list of iphone69 iphone63 ipad13 duo (default: all four).
# Raw captures go to Artifacts/AppStore-VERSION/raw, composed images to
# Artifacts/AppStore-VERSION/<language>/<device>/. Artifacts/ is never committed.
# Captures already there are kept, so a rerun resumes; --shots with --force
# retakes only the named shots, for screens that changed.
#
# Devices are captured one after another, so at most one shot simulator runs at
# a time. Needs the local, uncommitted tools: Tests/ExtensionUI/AppStoreScreenshotTests.swift,
# Scripts/capture_app_store_screenshots.sh and Scripts/compose_app_store_screenshots.py.
set -euo pipefail
cd "$(dirname "$0")/.."

derived=$HOME/Library/Developer/Xcode/DerivedData/Vime-shots
all_devices="iphone69 iphone63 ipad13 duo"

device_type() {
    case $1 in
        iphone69) echo "iPhone 18 Pro Max" ;;
        iphone63) echo "iPhone 18 Pro" ;;
        ipad13) echo "iPad Pro 13-inch (M5)" ;;
        duo) echo "iPhone Duo" ;;
        *) echo "Unknown device $1; use $all_devices" >&2; return 1 ;;
    esac
}
# The Duo is captured closed, on its outer display (1).
device_display() { [ "$1" = duo ] && echo 1 || true; }
sim_name() { echo "Vime Shots $1"; }
sim_udid() {
    xcrun simctl list devices -j | python3 -c '
import json, sys
name = sys.argv[1]
print(next((d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r
            if d["name"] == name and d.get("isAvailable")), ""))' "$(sim_name "$1")"
}
devices_arg() { echo "${1:-$all_devices}" | tr ',' ' '; }
need() { for f in "$@"; do [ -f "$f" ] || { echo "Missing local tool $f (uncommitted; it lives in the main checkout)" >&2; exit 2; }; done; }

command=${1:?usage: shots.sh setup|build|capture|compose|status}; shift
case $command in
setup)
    need Tests/ExtensionUI/AppStoreScreenshotTests.swift
    [ -d "$derived/Build/Products" ] || { echo "Run shots.sh build first" >&2; exit 2; }
    xctestrun=$(ls "$derived"/Build/Products/VimeExtensionTests_*.xctestrun | grep -vE -- '-(en|ja|ko|zh-Hans|zh-Hant)\.xctestrun$' | head -1)
    for device in $(devices_arg "${1:-}"); do
        udid=$(sim_udid "$device")
        if [ -z "$udid" ]; then
            udid=$(xcrun simctl create "$(sim_name "$device")" "$(device_type "$device")")
            # Slim simulators boot lighter; the Duo's SpringBoard crashes when slimmed.
            if [ "$device" != duo ] && command -v simslim > /dev/null; then simslim on "$udid" || true; fi
        fi
        echo "$device: $udid, adding Vime with full access" >&2
        xcrun simctl boot "$udid" 2> /dev/null || true
        xcrun simctl bootstatus "$udid" > /dev/null
        TEST_RUNNER_VIME_SHOTS_SETUP=1 xcodebuild test-without-building -xctestrun "$xctestrun" \
            -destination "platform=iOS Simulator,id=$udid" \
            -only-testing:VimeExtensionUITests/AppStoreScreenshotTests/testPrepareKeyboard -quiet
        xcrun simctl shutdown "$udid"
    done ;;
build)
    xcodebuild build-for-testing -project Vime.xcodeproj -scheme VimeExtensionTests \
        -destination "generic/platform=iOS Simulator" -derivedDataPath "$derived" -quiet \
        COMPILATION_CACHE_ENABLE_CACHING=YES CLANG_ENABLE_COMPILE_CACHE=YES SWIFT_ENABLE_COMPILE_CACHE=YES \
        "COMPILATION_CACHE_CAS_PATH=$HOME/Library/Developer/Xcode/DerivedData/CompilationCache.noindex" ;;
capture)
    need Scripts/capture_app_store_screenshots.sh Tests/ExtensionUI/AppStoreScreenshotTests.swift
    version=${1:?usage: shots.sh capture VERSION [DEVICES] [options]}; shift
    devices=$all_devices
    if [ $# -gt 0 ] && [[ $1 != --* ]]; then devices=$(devices_arg "$1"); shift; fi
    while [ $# -gt 0 ]; do
        case $1 in
            --languages) export VIME_SHOT_LANGUAGES=$2; shift 2 ;;
            --shots) export VIME_SHOTS=$2; shift 2 ;;
            --force) export VIME_SHOTS_FORCE=1; shift ;;
            *) echo "Unknown option $1" >&2; exit 2 ;;
        esac
    done
    raw=Artifacts/AppStore-$version/raw
    for device in $devices; do
        udid=$(sim_udid "$device")
        [ -n "$udid" ] || { echo "No simulator for $device; run shots.sh setup $device" >&2; exit 2; }
        reboot=""; [ "$device" = ipad13 ] && reboot=1  # the iPad status bar shows a date
        VIME_DERIVED_DATA=$derived VIME_REBOOT_PER_LANGUAGE=$reboot \
            bash Scripts/capture_app_store_screenshots.sh "$device" "$udid" "$raw" $(device_display "$device")
        xcrun simctl shutdown "$udid" 2> /dev/null || true
    done ;;
compose)
    need Scripts/compose_app_store_screenshots.py
    version=${1:?usage: shots.sh compose VERSION --bezels DIR}; shift
    [ "${1:-}" = --bezels ] || { echo "Pass --bezels with the Apple product bezel folder (never committed)" >&2; exit 2; }
    python3 Scripts/compose_app_store_screenshots.py "Artifacts/AppStore-$version/raw" "Artifacts/AppStore-$version" --bezels "$2" ;;
status)
    version=${1:?usage: shots.sh status VERSION}
    raw=Artifacts/AppStore-$version/raw
    for device in $all_devices; do
        for lang in zh-Hans zh-Hant ja en ko; do
            shots=$(ls "$raw" 2> /dev/null | sed -nE "s/^$device-$lang-([0-9][0-9])-.*\.png$/\1/p" | tr '\n' ' ')
            printf '%-9s %-8s %s\n' "$device" "$lang" "${shots:-none}"
        done
    done ;;
*) echo "Unknown command $command" >&2; exit 2 ;;
esac
