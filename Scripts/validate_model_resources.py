"""Validate the Japanese ja-v6 and Chinese zh-v2 models before a Release build,
and that no retired model files are still bundled."""
import argparse
import hashlib
import json
import sys
from pathlib import Path, PurePosixPath


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(65536), b""):
            value.update(chunk)
    return value.hexdigest()


def validate_kvbatch4(resources, manifest_name, resource_name, tokenizer_name, expected_format, label):
    manifest = json.loads((resources / manifest_name).read_text())
    v4 = manifest["kv_batch_v4"]
    variant = v4.get("variant", {})
    functions = v4.get("functions", {})
    if (manifest["format"] != expected_format
            or v4["resource"] != resource_name
            or variant.get("name") != "fp32kv"
            or variant.get("kv") != "fp32" or variant.get("compute") != "fp32"
            or set(functions) != {"logits", "scored", "score", "prefix"}
            or any(functions[fn].get("batch_range") != [1, 16] for fn in ("logits", "scored", "score"))
            or functions["prefix"].get("batch_range") != [1, 1]
            or not {"atol", "rtol"} <= set(v4["alignment_tolerance"])):
        raise ValueError(f"{label} kvbatch-v4 manifest identity is invalid")
    if digest(resources / tokenizer_name) != manifest["tokenizer_sha256"]:
        raise ValueError(f"{label} tokenizer checksum mismatch")
    validate_compiled(resources / resource_name, v4["compiled_files_sha256"], f"{label} kvbatch-v4")


def validate_ja_v6(resources):
    """Runtime Japanese vimeml-ja-v6-20m kvbatch-v4 fp32kv package, tokenizer, and kana index."""
    validate_kvbatch4(resources, "VimeLMManifestJaKVBatchV4-fp32kv.json",
                      "TinyJapaneseV6KVBatchV4FP32KVINT8.mlmodelc",
                      "VimeJapaneseTokenizerV6.model",
                      "vime_ios_lm_ja_kv_batch_v4", "ja-v6-20m")
    index = json.loads((resources / "VimeJapaneseKanaIndexV6.json").read_text())
    if index.get("format") != "vimeml_ja_kana_index_v1" or not index.get("by_reading"):
        raise ValueError("ja-v6-20m kana index identity is invalid")
    return "vimeml-ja-v6-20m kvbatch-v4-fp32kv"


def validate_zh_v2(resources):
    """The Chinese keyboard's model: zh-v2-20m as kvbatch-v4 fp32kv package
    and its tokenizer. Keyboard extension only."""
    validate_kvbatch4(resources, "VimeLMManifestZhV2KVBatchV4-fp32kv.json",
                      "TinyChineseV2KVBatchV4FP32KVINT8.mlmodelc",
                      "VimeChineseTokenizerV1.model",
                      "vime_ios_lm_zh_kv_batch_v4", "zh-v2-20m")
    retired = [name for name in ("VimeLMManifestZhV1.json", "VimeLMManifestZhV1KVBatchV3.json",
                                 "VimeLMManifestZhKVBatchV4-fp32kv.json",
                                 "TinyChineseV1INT8.mlmodelc", "TinyChineseV1KVChunkINT8.mlmodelc",
                                 "TinyChineseV1KVBatchV2INT8.mlmodelc", "TinyChineseV1KVBatchV3INT8.mlmodelc",
                                 "TinyChineseV1KVSequenceINT8.mlmodelc",
                                 "TinyChineseKVBatchV4FP32KVINT8.mlmodelc") if (resources / name).exists()]
    if retired:
        raise ValueError(f"retired zh-v1 packages are still bundled: {', '.join(retired)}")
    return "vimeml-zh-v2-20m kvbatch-v4-fp32kv"


def fnv1a(data):
    value = 0xCBF29CE484222325
    for byte in data:
        value = ((value ^ byte) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value.to_bytes(8, "little")


def validate_semantic_table(resources):
    """The word direction table must be built from the bundled Chinese model:
    the engine silently ignores one that is not."""
    with (resources / "VimeSemanticZh.bin").open("rb") as source:
        header = source.read(64)
    expected = b"".join(fnv1a((resources / name).read_bytes()) for name in (
        "VimeLMManifestZhV2KVBatchV4-fp32kv.json", "VimeChineseTokenizerV1.model"))
    if header[:4] != b"VSEM" or header[16:32] != expected:
        raise ValueError("VimeSemanticZh.bin was built for another Chinese model; run Scripts/Semantic/build.sh")


def validate_compiled(model, expected, label):
    actual = {p.relative_to(model).as_posix() for p in model.rglob("*") if p.is_file()}
    if not expected or actual != set(expected):
        raise ValueError(f"{label} compiled model is missing or its file set differs")
    for name, checksum in expected.items():
        relative = PurePosixPath(name)
        path = model / name
        if (relative.is_absolute() or ".." in relative.parts
                or not path.resolve().is_relative_to(model.resolve())
                or digest(path) != checksum):
            raise ValueError(f"{label} model checksum mismatch: {name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resources", type=Path,
                        default=Path(__file__).resolve().parents[1] / "Shared/Resources")
    args = parser.parse_args()
    try:
        ja_v6 = validate_ja_v6(args.resources)
        retired_ja = [name for name in ("VimeLMManifestV21.json", "VimeJapaneseTokenizerV2.model",
                                        "TinyJapaneseV21INT8.mlmodelc",
                                        "VimeLMManifestV42.json", "VimeJapaneseTokenizerV4.model",
                                        "TinyJapaneseV42INT8.mlmodelc") if (args.resources / name).exists()]
        if retired_ja:
            raise ValueError(f"retired Japanese model files are still bundled: {', '.join(retired_ja)}")
        chinese = validate_zh_v2(args.resources)
        validate_semantic_table(args.resources)
    except (OSError, ValueError, KeyError) as error:
        print(f"error: Vime model preflight failed: {error}.", file=sys.stderr)
        return 1
    print(f"Vime model preflight passed: Japanese {ja_v6}; Chinese {chinese}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
