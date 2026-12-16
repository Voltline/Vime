#!/bin/bash
# Resolve the sibling package before Xcode opens the project. Never change an existing checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
rev=$(cat Packages/VimeEngine.revision)
[[ $rev =~ ^[0-9a-f]{40}$ ]] || { echo "Invalid engine revision" >&2; exit 1; }
engine=../Vime-Engine
if [[ ! -e $engine ]]; then
    staging=$(mktemp -d ../Vime-Engine.XXXXXXXX)
    git -C "$staging" init -q
    git -C "$staging" remote add origin https://github.com/Voltline/Vime-Engine.git
    git -C "$staging" fetch --depth=1 origin "$rev"
    git -C "$staging" checkout -q --detach "$rev"
    mv "$staging" "$engine"
fi
if [[ ! -f "$engine/Package.swift" || $(git -C "$engine" rev-parse HEAD) != "$rev" ]]; then
    echo "Expected Vime-Engine $rev at $engine. Existing checkout left unchanged." >&2
    exit 1
fi
git -C "$engine" diff --quiet HEAD -- || { echo "Local engine changes at $engine" >&2; exit 1; }
echo "Vime-Engine $rev"
