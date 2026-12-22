#!/bin/bash
set -euo pipefail
ios=$(cd "$(dirname "$0")/../.." && pwd)
export VIME_RESOURCES="$ios/Shared/Resources"
cd "$1"
pin=$(cat "$ios/Packages/VimeEngine.revision")
test "$(git rev-parse HEAD:Sources)" = "$(git rev-parse "$pin:Sources")"
dest=$(mktemp -d /private/tmp/vime-m8-replay.XXXXXX)
echo "$dest"
out=.build/out/Products/Debug
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" -D VIME_DEVICE_BUILD "$ios/Shared/UI/Keyboard/M8MenuBreakdown.swift" "$ios/Scripts/M8/CheckMenus.swift" "$out"/*.o -lc++ -o "$dest/check"
"$dest/check"
if [[ "${2:-}" == --check-only ]]; then exit 0; fi
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" -D VIME_DEVICE_BUILD "$ios/Shared/UI/Keyboard/M8MenuBreakdown.swift" "$ios/Scripts/M8/MenuReplay.swift" "$out"/*.o -lc++ -o "$dest/session"
python3 "$ios/Scripts/M8/cases.py" Tools/M8/holdout.tsv > "$dest/inputs"
"$dest/session" "$VIME_RESOURCES" "$dest" <"$dest/inputs" >"$dest/flags"
