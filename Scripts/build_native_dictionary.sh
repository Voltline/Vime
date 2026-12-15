#!/bin/bash
# Builds the native engine's dictionary into Shared/Resources/native.vdict,
# with the component table for radical lookup beside it
# (Shared/Resources/vime_radical.dict.yaml).
#
#   Scripts/build_native_dictionary.sh [source cache dir] [--fetch]
#
# One pack holds every layout of Chinese, Japanese, Korean and English.
# Packages/VimeEngine/Native/tools/language_pack.py compiles it from sources
# pinned to a commit and a SHA-256 (Packages/VimeEngine/Native/data/sources.json,
# with their licenses), plus the words this repository curates for the old
# engines, so both engines know them:
#
#   Chinese    Scripts/rime_words.txt, iOS glyph coverage Scripts/ios_han_glyphs.txt
#   Japanese   Scripts/japanese_words.txt, Shared/Resources/SupplementalLexicon.json,
#              spelling preferences Shared/Resources/OrthographyPreferences.json
#
# The first run needs --fetch and a signed-in GitHub CLI and downloads the
# sources into the cache (default /private/tmp/vime-native-sources); later runs
# work offline from it. The same sources give the same file.
#
# The host reads its other tables (KatakanaEnglish.tsv, the prediction
# blocklists, KoreanLexicon.bin…) from the folder of the dictionary, which in
# the keyboard extension is the bundle these files share. Only the extension
# carries the dictionary; the app finds it there (Bundle.keyboardResources).
set -euo pipefail
cd "$(dirname "$0")/.."
cache=/private/tmp/vime-native-sources
if [ $# -gt 0 ] && [[ $1 != --* ]]; then cache=$1; shift; fi
native=Packages/VimeEngine/Native
work=$(mktemp -d "${VIME_TMP:-/private/tmp/vime}/native-dictionary.XXXXXX" 2>/dev/null || mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$cache"

echo "Compiling the dictionary compiler" >&2
xcrun clang++ -std=c++20 -O2 -DNDEBUG -w -I"$native/include" -I"$native/src" \
    "$native/tools/dictc.cpp" "$native"/src/{dictionary,chinese,japanese,korean,english,personal,session}.cpp \
    -o "$work/vime-dictc"

echo "Compiling the language pack" >&2
python3 -B "$native/tools/language_pack.py" "$work/all.vdict" --cache "$cache" --compiler "$work/vime-dictc" \
    --layouts zh nineKey shuangpin bopomofo cangjie quick wubi jyutping ja korean english \
    --zh-supplement Scripts/rime_words.txt --zh-collocations Scripts/rime_collocations.txt \
    --zh-web-collocations Scripts/rime_collocations_web.txt --zh-bangumi Scripts/rime_bangumi.txt \
    --zh-glyphs Scripts/ios_han_glyphs.txt \
    --zh-downweight-hashes Scripts/rime_downweights.sha256 \
    --zh-soft-downweight-hashes Scripts/rime_soft_downweights.sha256 \
    --ja-supplement Scripts/japanese_words.txt --ja-supplement Shared/Resources/SupplementalLexicon.json \
    --ja-orthography Shared/Resources/OrthographyPreferences.json "$@"

echo "Collecting the host resources" >&2
python3 -B "$native/tools/host_resources.py" "$work/all.vdict" "$work/engine" --radical-cache "$cache" "$@"

cp "$work/engine/native.vdict" Shared/Resources/native.vdict
cp "$work/engine/vime_radical.dict.yaml" Shared/Resources/vime_radical.dict.yaml
shasum -a 256 Shared/Resources/native.vdict Shared/Resources/vime_radical.dict.yaml
ls -l Shared/Resources/native.vdict | awk '{printf "native.vdict: %.1f MiB\n", $5 / 1048576}'
