#!/bin/bash
# Build the frozen Swift reference in a separate checkout. No legacy code is linked to Native.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
resources=$(cd "${1:?usage: capture.sh /path/to/Shared/Resources output.json}" && pwd)
out=${2:?missing output file}
scratch=${VIME_PROBE_DIR:-$(mktemp -d)}
ref=0a20e47f2ef1ece6490c8208d08e9d5347d21766
mkdir -p "$scratch/legacy"
if [ ! -f "$scratch/legacy/Package.swift" ]; then
    git -C "$here/../.." archive "$ref" | tar -x -C "$scratch/legacy"
    python3 - "$scratch/legacy/Package.swift" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
p.write_text(p.read_text().replace('targets: [\n', '''targets: [
        .executableTarget(name: "LegacyProbe", dependencies: ["VimeCore", "VimeDictionary"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
''', 1))
PY
fi
mkdir -p "$scratch/legacy/Sources/LegacyProbe"
cp "$here/LegacyProbe.swift" "$scratch/legacy/Sources/LegacyProbe/"
swift build --package-path "$scratch/legacy" --product LegacyProbe --disable-automatic-resolution -j 4
bin=$(swift build --package-path "$scratch/legacy" --show-bin-path)
# macOS SwiftPM nests resources under Contents/Resources. Legacy iOS reads the flat bundle.
for bundle in "$bin"/AzooKey*DefaultDictionary.bundle; do
    for item in Dictionary EmojiDictionary; do
        if [ ! -d "$bundle/$item" ]; then ln -s "Contents/Resources/$item" "$bundle/$item"; fi
        test -d "$bundle/$item"
    done
done
for asset in "$resources"/*; do
    dest="$bin/$(basename "$asset")"
    if [ ! -e "$dest" ]; then ln -s "$asset" "$dest"; fi
done
"$bin/LegacyProbe" "${3:-$here/cases.json}" "$out"
