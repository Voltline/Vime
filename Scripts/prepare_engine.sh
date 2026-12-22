#!/bin/bash
# Puts the engine source at the revision this repository pins into
# .build/VimeEngine, where Packages/VimeEngine points. App builds do not need
# it; the Rime dictionary tools and eval.sh --mac do.
#
#   Scripts/prepare_engine.sh                       fetch or move to the pin
#   VIME_ENGINE_DIR=/path Scripts/prepare_engine.sh use that checkout instead,
#                                                   until the next plain run
# Local changes in .build/VimeEngine are never overwritten.
set -euo pipefail
cd "$(dirname "$0")/.."
rev=$(cat Packages/VimeEngine.revision)
[[ $rev =~ ^[0-9a-f]{40}$ ]] || { echo "Invalid engine revision" >&2; exit 1; }
engine=.build/VimeEngine
pinned=.build/VimeEngine-pinned
mkdir -p .build
if [ -n "${VIME_ENGINE_DIR:-}" ]; then
    source=$(cd "$VIME_ENGINE_DIR" && pwd -P)
    [ -f "$source/Package.swift" ] || { echo "No engine package at $source" >&2; exit 1; }
    ln -sfn "$source" "$engine"
    echo "Vime-Engine $(git -C "$source" rev-parse HEAD) at $source"
    exit
fi
if [ ! -e "$pinned/.git" ]; then
    git init -q "$pinned"
    git -C "$pinned" remote add origin https://github.com/Voltline/Vime-Engine.git
fi
if [ "$(git -C "$pinned" rev-parse -q --verify HEAD || true)" != "$rev" ]; then
    [ -z "$(git -C "$pinned" status --porcelain)" ] || { echo "Local changes in $pinned; left unchanged" >&2; exit 1; }
    echo "fetching Vime-Engine ${rev:0:7} ..." >&2
    git -C "$pinned" fetch -q --depth=1 origin "$rev"
    git -C "$pinned" checkout -q --detach "$rev"
fi
# The Japanese dictionaries. Does nothing when they are already in place.
git -C "$pinned" submodule update -q --init --depth=1
[ -z "$(git -C "$pinned" status --porcelain)" ] || { echo "Local changes in $pinned" >&2; exit 1; }
ln -sfn VimeEngine-pinned "$engine"
echo "Vime-Engine $rev"
