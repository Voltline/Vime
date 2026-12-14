#!/usr/bin/env bash
set -euo pipefail
if [[ $# -ne 5 ]]; then
    echo "usage: build.sh Vime revision simulator-build full.vdict new-output-directory" >&2
    exit 2
fi
native=$(cd "$(dirname "$0")/../.." && pwd)
revision=$(git -C "$1" rev-parse --verify "$2^{commit}")
client() { git -C "$client_repo" show "$revision:Shared/$1.swift"; }
client_repo=$1
cmake --build "$3" --target vime-host
mkdir "$5"
out=$(cd "$5" && pwd)
app="$out/HostProbe.app"
mkdir "$app"
printf '%s\n' "$revision" > "$out/client-revision"
client Host/KeyboardHostConnection > "$out/KeyboardHostConnection.swift"
client Host/KeyboardPreedit > "$out/KeyboardPreedit.swift"
client Input/KeyboardCalculation > "$out/KeyboardCalculation.swift"
# The keyboard edit and context declarations share files with the legacy
# session protocol. Compile only the types the real host connection consumes.
{
    echo 'import Foundation'
    client Input/KeyboardInputSession | sed -n '/^nonisolated enum KeyboardInputLanguage:/,/^}/p; /^nonisolated enum KeyboardEdit:/,/^}/p'
    client Candidates/Learning/CandidateLearningFeedback | sed -n '/^nonisolated struct KeyboardLearningContext:/,/^}/p'
} > "$out/HostTypes.swift"
xcrun --sdk iphonesimulator swiftc -O -target arm64-apple-ios18.0-simulator \
    -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -I "$native/host/include" \
    "$native/swift/Session.swift" "$native/tests/ios/HostProbe.swift" "$out/"*.swift \
    "$3/host/libvime-host.a" "$3/libvime.a" -lc++ -o "$app/HostProbe"
xcrun otool -L "$app/HostProbe" > "$out/linked.txt"
if grep -Eiq 'librime|azookey|kanakanji' "$out/linked.txt"; then exit 1; fi
python3 "$native/tools/host_resources.py" "$4" "$app/engine"
cmp "$4" "$app/engine/native.vdict"
python3 - "$app/Info.plist" <<'PY'
import plistlib
import sys
import uuid
with open(sys.argv[1], "wb") as f:
    plistlib.dump(dict(CFBundleIdentifier="com.voltline.vime.nativeprobe.p" + uuid.uuid4().hex,
                       CFBundleExecutable="HostProbe", CFBundlePackageType="APPL",
                       CFBundleName="HostProbe", CFBundleVersion="1", CFBundleShortVersionString="1.0",
                       CFBundleSupportedPlatforms=["iPhoneSimulator"], UIDeviceFamily=[1, 2],
                       UILaunchScreen={}, MinimumOSVersion="18.0",
                       UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes": False}), f)
PY
codesign --force --sign - "$app"
codesign --verify "$app"
