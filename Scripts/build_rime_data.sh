#!/bin/bash
# Prebuilds the Chinese input data into Shared/Resources/RimeData.bundle.
#
#   Scripts/build_rime_data.sh [source cache dir] [--refresh-tatoeba]
#
# The schemas live in Packages/VimeEngine/Dependencies/VimeRime/Schema, the OpenCC data for
# traditional characters in Packages/VimeEngine/Dependencies/VimeRime/OpenCC. Scripts/build_rime_dicts.py
# generates the pinyin and English dictionaries from sources pinned to a commit
# or a SHA-256 and writes SOURCE.txt; Packages/VimeEngine/Dependencies/VimeRime/UPSTREAM.md lists
# them with their licenses. The first run downloads about 150 MB into the cache
# (default /private/tmp/vime-rime-sources; set HTTPS_PROXY if needed), and later
# runs work offline from it. The same sources give the same dictionaries.
#
# Tatoeba keeps only its current weekly export, so the phrase counts taken from
# it are checked in as Scripts/rime_collocations.txt; --refresh-tatoeba
# downloads the current export and counts again, which changes the result.
#
# Only compiled files ship, so the keyboard never deploys anything itself.
# Check the result with
#
#   swift test --package-path Packages/VimeEngine/Dependencies/VimeRime
set -euo pipefail
cd "$(dirname "$0")/.."
cache=/private/tmp/vime-rime-sources
# The cache folder is optional: an option in its place goes on to build_rime_dicts.py.
if [ $# -gt 0 ] && [[ $1 != --* ]]; then cache=$1; shift; fi
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cp Packages/VimeEngine/Dependencies/VimeRime/Schema/*.yaml "$work/"
# The fuzzy pinyin, nine-key and 双拼 schemas share the dictionary and differ in spelling only.
python3 Scripts/generate_pinyin_algebra.py --variants "$work"
# Rime compiles the schemas default.yaml lists.
python3 - "$work" <<'PY'
import pathlib, sys
work = pathlib.Path(sys.argv[1])
names = sorted(p.name.removesuffix(".schema.yaml") for p in work.glob("vime_pinyin_fuzzy*.schema.yaml"))
names += ["vime_t9", "vime_shuangpin_flypy", "vime_shuangpin_ziranma", "vime_shuangpin_mspy", "vime_shuangpin_sogou", "vime_shuangpin_abc", "vime_shuangpin_pyjj", "vime_bopomofo", "vime_cangjie5", "vime_quick5", "vime_wubi86", "vime_jyutping"]
default = work / "default.yaml"
anchor = "  - schema: vime_pinyin\n"
assert anchor in default.read_text() and names
default.write_text(default.read_text().replace(anchor, anchor + "".join(f"  - schema: {n}\n" for n in names), 1))
PY
python3 Scripts/build_rime_dicts.py "$work" --cache "$cache" ${1+"$@"}
python3 Scripts/build_rime_cangjie.py "$work" --cache "$cache"
python3 Scripts/build_rime_wubi.py "$work" --cache "$cache"
python3 Scripts/build_rime_radical.py "$work" --cache "$cache"
python3 Scripts/build_rime_cantonese.py "$work" --cache "$cache"
swift build -c release --package-path Packages/VimeEngine/Dependencies/VimeRime --product vime-rime-build >/dev/null
"$(swift build -c release --package-path Packages/VimeEngine/Dependencies/VimeRime --show-bin-path)/vime-rime-build" "$work" "$work/build"
out=Shared/Resources/RimeData.bundle
rm -rf "$out"; mkdir -p "$out"
cp "$work"/build/{default.yaml,vime_pinyin.schema.yaml,vime_t9.schema.yaml,vime_cangjie5.schema.yaml,vime_quick5.schema.yaml,vime_wubi86.schema.yaml} "$work"/build/vime_pinyin_fuzzy*.schema.yaml "$work"/build/vime_shuangpin_*.schema.yaml "$work"/build/vime_bopomofo.schema.yaml "$work"/build/vime_jyutping.schema.yaml "$out/"
cp "$work"/build/vime_pinyin.{prism,table,reverse}.bin "$work"/build/vime_pinyin_fuzzy*.prism.bin "$work"/build/vime_t9.prism.bin "$work"/build/vime_shuangpin_*.prism.bin "$work"/build/vime_bopomofo.prism.bin \
  "$work"/build/vime_english.{prism,table}.bin "$work"/build/vime_cangjie5.{prism,table}.bin "$work"/build/vime_quick5.{prism,table}.bin \
  "$work"/build/vime_wubi86.{prism,table,reverse}.bin "$work"/build/vime_jyutping.{prism,table}.bin \
  "$work"/build/vime_radical.{prism,table}.bin "$out/"
cp "$work/SOURCE.txt" "$out/"
# Simplified to traditional conversion for the traditional option, from the
# OpenCC data in Packages/VimeEngine/Dependencies/VimeRime/OpenCC (same commit as the vendored code).
mkdir -p "$out/opencc"
# s2twp adds Taiwan phrasing (软件 → 軟體) and character forms after s2t,
# for 注音; s2tw keeps only the character forms; t2s turns the
# traditional 仓颉 and 速成 tables simplified (五笔 turns traditional
# through s2t); t2hk gives 粤拼 Hong Kong forms.
cp Packages/VimeEngine/Dependencies/VimeRime/OpenCC/{s2t,s2tw,s2twp,t2s,t2hk}.json "$out/opencc/"
for dict in STPhrases STCharacters TWVariants TWPhrases TSCharacters HKVariants HKVariantsPhrases; do
  "$(swift build -c release --package-path Packages/VimeEngine/Dependencies/VimeRime --show-bin-path)/vime-rime-build" \
    --opencc "Packages/VimeEngine/Dependencies/VimeRime/OpenCC/$dict.txt" "$out/opencc/$dict.ocd2"
done
du -sh "$out"/*
