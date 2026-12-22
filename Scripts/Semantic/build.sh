#!/bin/bash
# Rebuilds Shared/Resources/VimeSemanticZh.bin, the M8 semantic nomination
# table, whenever the Chinese model or tokenizer changes (the engine refuses
# a table built for other model files). See README.md.
# Usage: ENGINE=/path/to/Vime-Engine [PYTHON=python-with-numpy] bash Scripts/Semantic/build.sh
# ENGINE must be the pinned revision, built with `swift build --build-tests`.
set -euo pipefail
: "${ENGINE:?Set ENGINE to a built Vime-Engine checkout}"
ios=$(cd "$(dirname "$0")/../.." && pwd)
here="$ios/Scripts/Semantic"
resources="$ios/Shared/Resources"
py="${PYTHON:-python3}"
dest=$(mktemp -d /private/tmp/vime-semantic.XXXXXX)
python3 "$here/words.py" > "$dest/words.txt"
cd "$ENGINE"
out=.build/out/Products/Debug
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" "$here/Extract.swift" "$out"/*.o -lc++ -o "$dest/extract"
"$dest/extract" "$resources" "$dest/words.txt" "$dest/extract.f32"
"$py" "$here/build_table.py" "$dest/words.txt" "$dest/extract.f32" "$resources" "$resources/VimeSemanticZh.bin"
rm -rf "$dest"
