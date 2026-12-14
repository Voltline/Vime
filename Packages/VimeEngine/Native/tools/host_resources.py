"""Prepare a versioned, portable host resource directory for either mobile platform."""
import argparse
import hashlib
from pathlib import Path
import shutil


def sha256(stream):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


MODELS = ("TinyChineseV2KVBatchV4FP32KVINT8.mlmodelc/model.vimeml", "VimeChineseTokenizerV1.model",
          "TinyJapaneseV6KVBatchV4FP32KVINT8.mlmodelc/model.vimeml", "VimeJapaneseTokenizerV6.model")


def version(digests):
    if len(digests) == 1:
        return digests["native.vdict"]
    return hashlib.sha256("".join(f"{k} {v}\n" for k, v in sorted(digests.items())).encode()).hexdigest()


AUXILIARY = ("KoreanLexicon.bin", "KatakanaEnglish.tsv", "PinyinFalseFriends.tsv", "LearningExclusions.bin",
             "PredictionBlocklist.bin", "PredictionBlocklistJapanese.bin", "PredictionBlocklistKorean.bin")
RADICAL = ("vime_radical.dict.yaml", "radical_pinyin.dict.yaml")


def resources(dictionary, models=None, tables=None):
    # A pack can provide its own tables without requiring the neural models.
    # Only package files the native host consumes, never the legacy engines.
    sources = {"native.vdict": dictionary}
    if models:
        sources.update({name: models / name for name in MODELS})
    for root in (dictionary.parent, tables, models):
        if root is None:
            continue
        for name in AUXILIARY:
            if (root / name).is_file():
                sources.setdefault(name, root / name)
        for name in RADICAL:
            if (root / name).is_file():
                sources.setdefault(RADICAL[0], root / name)
                break
    return sources


def prepare(assets, sources):
    if assets.exists() and any(assets.iterdir()):
        raise ValueError(f"expected an empty output directory: {assets}")
    for src in sources.values():
        if not src.is_file():
            raise FileNotFoundError(src)
    digests = {}
    for name, src in sources.items():
        dst = assets / name
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
        with dst.open("rb") as f:
            digests[name] = sha256(f)
    (assets / "VERSION").write_text(version(digests) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dictionary", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--tables", type=Path, help="optional directory of auxiliary tables")
    parser.add_argument("--models", type=Path, help="include both model and tokenizer pairs")
    parser.add_argument("--radical-cache", type=Path, help="verify and include the pinned component dictionary")
    parser.add_argument("--fetch", action="store_true", help="download a missing component dictionary via gh")
    args = parser.parse_args()
    if args.tables and not args.tables.is_dir():
        parser.error("--tables must be a directory")
    if args.fetch and not args.radical_cache:
        parser.error("--fetch requires --radical-cache")
    sources = resources(args.dictionary, args.models, args.tables)
    if args.radical_cache:
        from language_pack import checked
        sources[RADICAL[0]] = checked(args.radical_cache, "radical_pinyin.dict.yaml", args.fetch)
    prepare(args.output, sources)
    print(f"Prepared {len(sources)} resources in {args.output}")


if __name__ == "__main__":
    main()
