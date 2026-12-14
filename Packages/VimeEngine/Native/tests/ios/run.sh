#!/usr/bin/env bash
set -euo pipefail
out=$(cd "$1" && pwd)
app="$out/HostProbe.app"
codesign --verify "$app"
bundle=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
[[ $bundle =~ ^com\.voltline\.vime\.nativeprobe\.p[0-9a-f]{32}$ ]]
exec simlease run --agent vime-native-host --device-kind sim --wait 10m \
    --purpose "Native UIKit marked text regression" -- /bin/bash -eu -c '
    sim() { xcrun simctl "$1" "$SIMLEASE_UDID" "${@:2}"; }
    sim bootstatus -b
    if sim get_app_container "$2" app >/dev/null 2>&1; then exit 1; fi
    sim install "$1"
    bundle=$2
    cleanup() { sim uninstall "$bundle"; }
    trap cleanup EXIT
    for pass in cold reopen; do
        log="$3/$pass.log"
        python3 -c "import subprocess,sys; subprocess.run(sys.argv[1:], check=True, timeout=120)" \
            xcrun simctl launch --console "$SIMLEASE_UDID" "$bundle" > "$log" 2>&1 || { tail -24 "$log"; exit 1; }
        grep -E "NATIVE UIKIT| OK$" "$log" || true
        grep -q "NATIVE UIKIT PASSED" "$log"
    done
' bash "$app" "$bundle" "$out"
