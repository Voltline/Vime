#!/bin/bash
# Embeds a committed snapshot of Vime-Engine into Packages/VimeEngine/ and
# verifies the resulting git tree matches the engine commit identically.
#
#   Scripts/sync_engine.sh <path-to-Vime-Engine> [ref] [--rebuild-dict]
#
# Default ref: origin/feat/native-engine.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ $# -lt 1 ]; then
    echo "usage: $0 <path-to-Vime-Engine> [ref] [--rebuild-dict]" >&2
    exit 2
fi

engine_repo=$1
shift
ref="origin/feat/native-engine"
rebuild_dict=0
for arg in "$@"; do
    case "$arg" in
        --rebuild-dict) rebuild_dict=1 ;;
        -*) echo "Unknown flag: $arg" >&2; exit 2 ;;
        *) ref=$arg ;;
    esac
done

engine_sha=$(git -C "$engine_repo" rev-parse --short "$ref")
engine_tree=$(git -C "$engine_repo" rev-parse "${ref}^{tree}")
prev_tree=$(git rev-parse HEAD:Packages/VimeEngine 2>/dev/null || true)

if [ "$engine_tree" = "$prev_tree" ]; then
    echo "Packages/VimeEngine already matches $ref ($engine_sha, tree $engine_tree)."
    exit 0
fi

dict_inputs_changed=0
if [ -n "$prev_tree" ]; then
    changed_files=$(git -C "$engine_repo" diff --name-only "$prev_tree" "$engine_tree" 2>/dev/null || true)
    if printf '%s\n' "$changed_files" | grep -qE '^Native/(tools/(language_pack\.py|dictc\.cpp)|data/sources\.json|src/dictionary\.hpp)$'; then
        dict_inputs_changed=1
    fi
fi

rm -rf Packages/VimeEngine
mkdir -p Packages/VimeEngine
git -C "$engine_repo" archive "$ref" | tar -x -C Packages/VimeEngine

git add Packages/VimeEngine
embed_tree=$(git write-tree --prefix=Packages/VimeEngine/)
if [ "$embed_tree" != "$engine_tree" ]; then
    echo "Tree mismatch: embedded $embed_tree != engine $engine_tree" >&2
    exit 1
fi

echo "Synced Packages/VimeEngine to $ref ($engine_sha, tree $embed_tree)."
if [ "$rebuild_dict" = 1 ]; then
    Scripts/build_native_dictionary.sh
elif [ "$dict_inputs_changed" = 1 ]; then
    echo "Dictionary inputs changed; run Scripts/build_native_dictionary.sh before testing."
fi
