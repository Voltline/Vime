#!/bin/bash
set -euo pipefail
if [[ $# -ne 2 ]]; then
    echo "usage: $0 simulator-build-directory full.vdict" >&2
    exit 2
fi
native=$(cd "$(dirname "$0")/.." && pwd)
build=$1
cmake --build "$build" --target vime-host
xcrun --sdk iphonesimulator swiftc -O -target arm64-apple-ios18.0-simulator \
    -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -I "$native/host/include" \
    "$native/swift/Session.swift" "$native/tests/AppleHost.swift" \
    "$build/host/libvime-host.a" "$build/libvime.a" -lc++ -o "$build/AppleHost"
exec simlease run --agent vime-native-host --device-kind sim --wait 10m \
    --purpose "Native Swift session regression" -- /bin/bash -eu -c '
    xcrun simctl bootstatus "$SIMLEASE_UDID" -b
    xcrun simctl spawn "$SIMLEASE_UDID" "$1" "$2"
' bash "$build/AppleHost" "$2"
