#!/bin/bash
# Typesets the engine report into site/static/report. Needs TeX Live with
# XeLaTeX, ctex, STIX Two and Fandol. The PDFs are committed because the
# website workflow has no TeX.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
mkdir -p ../static/report
for language in zh-Hans en; do
  latexmk -xelatex -interaction=nonstopmode -halt-on-error -outdir="$work" "$language.tex"
  cp "$work/$language.pdf" "../static/report/vime-engine-$language.pdf"
  # The first page, shown beside the download on the engine page (sips is part of macOS).
  sips -s format jpeg -s formatOptions 70 -Z 900 "$work/$language.pdf" --out "../static/report/cover-$language.jpg" > /dev/null
done
