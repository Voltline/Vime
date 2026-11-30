#!/usr/bin/env python3
"""Generates the Cangjie 5 and Quick 5 Rime dictionaries for Vime.

    python3 Scripts/build_rime_cangjie.py <output dir> [--cache DIR]

Writes into <output dir>:

  cangjie5.stem.dict.yaml  stem codes imported by vime_cangjie5
  vime_cangjie5.dict.yaml  Cangjie 5 base table weighted by rime-essay
  vime_quick5.dict.yaml    Cangjie 5 base + quick5.supplement weighted by rime-essay
  SOURCE.txt               appends pinned Cangjie/Quick/essay source records

Every upstream file is fetched at a pinned commit and verified by SHA-256.
Subsequent runs work offline from --cache.

Why single-character weights instead of use_preset_vocabulary: true?
  - Rime's preset vocabulary (rime-essay/essay.txt) expands multi-character
    phrases into both tables at compile time, inflating vime_cangjie5 +
    vime_quick5 from 2.88 MB to 30.14 MB (vime_quick5.table.bin alone reaches
    16.82 MB despite Quick being single-character oriented).
  - Using rime-essay-simp (the simplified list already used by pinyin) would
    produce wrong Traditional frequencies.
  - Injecting only single-character Traditional weights from rime/rime-essay
    keeps shipped binaries at 2.88 MB total while giving accurate frequency
    ranking for both Cangjie and Quick (including Hong Kong / Cantonese chars).
"""
import argparse
import hashlib
import urllib.request
from pathlib import Path

GITHUB = "https://raw.githubusercontent.com"

SOURCES = {
    "rime-cangjie": (
        "rime/rime-cangjie",
        "fcb3d7dd94ac1304663d575727d24d8107f6b082",
        "2026-10-30",
        "LGPL-3.0; base table GPL (chinesecj.com)",
    ),
    "rime-quick": (
        "rime/rime-quick",
        "207d1efcc0dc9574510b61be861544edcf993736",
        "2026-11-10",
        "LGPL-3.0",
    ),
    "rime-essay": (
        "rime/rime-essay",
        "d95eeae056df429ecf993038c325a216f0b28c5b",
        "2026-11-12",
        "LGPL-3.0",
    ),
}

FILES = {
    "cangjie5_base": (
        "rime-cangjie",
        "cangjie5.base.dict.yaml",
        "0b7a801720bbf04cea06c55577c159e2e67b9bbb763bf00026a8520497772799",
    ),
    "cangjie5_stem": (
        "rime-cangjie",
        "cangjie5.stem.dict.yaml",
        "a15208351dbc33d5ade8d16ece75907ef2a7310e3962f4e54003dab9bbd49b8a",
    ),
    "quick5_supplement": (
        "rime-quick",
        "quick5.supplement.dict.yaml",
        "c7e38622084f4be1c64a240f64e41ec5571da22563e60ea14028945e3f76a4b7",
    ),
    "essay_hant": (
        "rime-essay",
        "essay.txt",
        "e7068093fad10a6d86b3a68f1067df474a01383b212bfa9836c6b99adac26ecb",
    ),
}


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def fetch_file(cache: Path, key: str) -> Path:
    source_key, rel_path, expected_sha = FILES[key]
    repo, commit, _, _ = SOURCES[source_key]
    dest = cache / "cangjie" / source_key / commit / rel_path
    if dest.exists():
        digest = sha256_bytes(dest.read_bytes())
        if digest == expected_sha:
            return dest
        dest.unlink()
    url = f"{GITHUB}/{repo}/{commit}/{rel_path}"
    dest.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(url) as resp:
        data = resp.read()
    digest = sha256_bytes(data)
    if digest != expected_sha:
        raise RuntimeError(
            f"SHA-256 mismatch for {url}: got {digest}, expected {expected_sha}"
        )
    dest.write_bytes(data)
    return dest


def load_essay_char_weights(path: Path) -> dict[str, int]:
    weights: dict[str, int] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 2 and len(parts[0]) == 1:
            try:
                value = int(parts[1])
            except ValueError:
                continue
            if value > weights.get(parts[0], 0):
                weights[parts[0]] = value
    return weights


def load_dict_entries(path: Path) -> list[tuple[str, str]]:
    entries: list[tuple[str, str]] = []
    in_body = False
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.strip() == "...":
            in_body = True
            continue
        if not in_body or not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 2:
            entries.append((parts[0], parts[1]))
    return entries


def append_sources(source_txt: Path) -> None:
    existing = source_txt.read_text(encoding="utf-8").splitlines() if source_txt.exists() else []
    existing_set = set(existing)
    additions = []
    for repo, commit, rev_date, license_name in SOURCES.values():
        line = f"{repo} {commit} {rev_date} ({license_name})"
        if line not in existing_set:
            additions.append(line)
    if additions:
        lines = existing + additions
        source_txt.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("output", type=Path)
    parser.add_argument("--cache", type=Path, default=Path("/private/tmp/vime-rime-sources"))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)

    base_path = fetch_file(args.cache, "cangjie5_base")
    stem_path = fetch_file(args.cache, "cangjie5_stem")
    supp_path = fetch_file(args.cache, "quick5_supplement")
    essay_path = fetch_file(args.cache, "essay_hant")

    weights = load_essay_char_weights(essay_path)
    base_entries = load_dict_entries(base_path)
    supp_entries = load_dict_entries(supp_path)

    (args.output / "cangjie5.stem.dict.yaml").write_bytes(stem_path.read_bytes())

    with (args.output / "vime_cangjie5.dict.yaml").open("w", encoding="utf-8") as out:
        out.write(
            "# Generated by Scripts/build_rime_cangjie.py; sources in SOURCE.txt.\n"
            "---\n"
            'name: "vime_cangjie5"\n'
            'version: "1.0"\n'
            "sort: by_weight\n"
            "use_preset_vocabulary: false\n"
            "columns:\n"
            "  - text\n"
            "  - code\n"
            "  - weight\n"
            "  - stem\n"
            "import_tables:\n"
            "  - cangjie5.stem\n"
            "encoder:\n"
            "  exclude_patterns:\n"
            "    - '^x.*$'\n"
            "    - '^z.*$'\n"
            "  rules:\n"
            "    - length_equal: 2\n"
            '      formula: "AaAzBaBbBz"\n'
            "    - length_equal: 3\n"
            '      formula: "AaAzBaBzCz"\n'
            "    - length_in_range: [4, 10]\n"
            '      formula: "AaBzCaYzZz"\n'
            "  tail_anchor: \"'\"\n"
            "...\n"
        )
        for text, code in base_entries:
            out.write(f"{text}\t{code}\t{weights.get(text, 0)}\n")

    with (args.output / "vime_quick5.dict.yaml").open("w", encoding="utf-8") as out:
        out.write(
            "# Generated by Scripts/build_rime_cangjie.py; sources in SOURCE.txt.\n"
            "---\n"
            'name: "vime_quick5"\n'
            'version: "1.0"\n'
            "sort: by_weight\n"
            "use_preset_vocabulary: false\n"
            "columns:\n"
            "  - text\n"
            "  - code\n"
            "  - weight\n"
            "...\n"
        )
        for text, code in base_entries + supp_entries:
            out.write(f"{text}\t{code}\t{weights.get(text, 0)}\n")

    append_sources(args.output / "SOURCE.txt")


if __name__ == "__main__":
    main()
