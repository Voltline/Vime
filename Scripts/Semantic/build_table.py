"""Builds Shared/Resources/VimeSemanticZh.bin from extract's output (see
README.md). Needs NumPy. The steps are those of the P2.3b research table:

1. Each word's next-token log probabilities, renormalized over the 1024 tokens.
2. Centred on the mean of the fixed public set fit.txt (498 words).
3. Projected on the first 64 principal directions of that set, unit length.
4. Quantized per row: scale = max |x| / 127, values rounded to Int8.

The header carries the fingerprint of the model files (FNV-1a 64 of the
Chinese manifest, then of the tokenizer); the engine refuses a table whose
fingerprint differs from the bundled model's.

Usage: python3 build_table.py words.txt extract.f32 RESOURCES OUT
"""
import struct
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).parent
DIMS = 64


def fnv(data):
    h = 14695981039346656037
    for b in data:
        h = ((h ^ b) * 1099511628211) & ((1 << 64) - 1)
    return h


def main():
    words_path, values_path, resources, out_path = sys.argv[1:5]
    words = Path(words_path).read_text(encoding="utf-8").split()
    fit = (HERE / "fit.txt").read_text(encoding="utf-8").split()
    v = np.fromfile(values_path, "<f4").reshape(len(words), 1024).astype(float)
    v -= np.logaddexp.reduce(v, axis=1, keepdims=True)
    assert np.isfinite(v).all()
    index = {w: i for i, w in enumerate(words)}
    rows = [index[w] for w in fit]
    v -= v[rows].mean(0)
    z = v @ np.linalg.svd(v[rows], full_matrices=False)[2][:DIMS].T
    z = (z / np.linalg.norm(z, axis=1)[:, None]).astype("<f4")
    scale = (np.max(abs(z), axis=1) / 127).astype("<f4")
    q = np.rint(z / scale[:, None]).clip(-127, 127).astype("i1")
    order = sorted(range(len(words)), key=lambda i: fnv(words[i].encode()))
    keys = np.array([fnv(words[i].encode()) for i in order], dtype="<u8")
    assert len(set(keys.tolist())) == len(words) and scale.min() > 0
    res = Path(resources)
    fingerprint = struct.pack("<QQ", fnv((res / "VimeLMManifestZhV2KVBatchV4-fp32kv.json").read_bytes()),
                              fnv((res / "VimeChineseTokenizerV1.model").read_bytes()))
    n = len(words)
    hash_offset, row_offset = 64, 64 + 8 * n
    total = row_offset + n * (4 + DIMS)
    header = b"VSEM" + struct.pack("<IIHBB", 1, n, DIMS, 2, 0) + fingerprint + struct.pack("<QQQ", hash_offset, row_offset, total)
    header += b"\0" * (64 - len(header))
    with open(out_path, "wb") as f:
        f.write(header)
        keys.tofile(f)
        for i in order:
            scale[i].tofile(f)
            q[i].tofile(f)
    assert Path(out_path).stat().st_size == total
    print("words", n, "bytes", total)


if __name__ == "__main__":
    main()
