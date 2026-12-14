#!/usr/bin/env bash
# Only install to an empty probe namespace on an explicitly selected emulator.
set -euo pipefail
: "${ANDROID_SERIAL:?select an Android emulator}"
[[ "$ANDROID_SERIAL" == emulator-* ]]
device() { adb -s "$ANDROID_SERIAL" "$@"; }
[[ $(device shell getprop ro.kernel.qemu | tr -d '\r') == 1 ]]
package=com.voltline.vime.nativeprobe
runner=com.voltline.vime.NativeInstrumentation
success='NATIVE PROBE PASSED'
if [[ ${1:-} == --parity ]]; then
    package=com.voltline.vime.parity
    runner=com.voltline.vime.ParityInstrumentation
    success='PARITY PASSED'
    shift
fi
[[ $# == 1 ]]
apk="$1/app/build/outputs/apk/debug/app-debug.apk"
test="$1/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk"
package_name() { aapt dump badging "$1" | sed -n "s/^package: name='\([^']*\)'.*/\1/p"; }
[[ $(package_name "$apk") == "$package" && $(package_name "$test") == "$package.test" ]]
existing=$(device shell pm list packages "$package")
if [[ -n "$existing" ]]; then
    echo "A native probe is already installed. Choose a clean emulator." >&2
    exit 1
fi
main_installed=no
test_installed=no
cleanup() {
    if [[ $test_installed == yes ]]; then device uninstall "$package.test"; fi
    if [[ $main_installed == yes ]]; then device uninstall "$package"; fi
}
trap cleanup EXIT
device install -R -t "$apk"
main_installed=yes
device install -R -t "$test"
test_installed=yes
for pass in cold reopen; do
    echo "$pass"
    device shell am instrument -w -r "$package.test/$runner" | tee "$1/$pass.log"
    grep -qF "$success" "$1/$pass.log"
    grep -q 'INSTRUMENTATION_CODE: -1' "$1/$pass.log"
done
