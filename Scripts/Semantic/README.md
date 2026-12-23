# Semantic nomination table

`Shared/Resources/VimeSemanticZh.bin` holds one 64-dimensional direction per
word for the option "按兴趣推荐简拼词" (off by default). The
engine reads it mapped (`ChineseSemanticTable`); nothing runs per word while
typing.

## Rebuild

Rebuild the table whenever the Chinese model or tokenizer changes. The header
carries a fingerprint of `VimeLMManifestZhV2KVBatchV4-fp32kv.json` and
`VimeChineseTokenizerV1.model`, and the engine refuses a table whose
fingerprint does not match the bundled files. The trial then nominates nothing
and every list stays as Rime and the model ordered it.

```bash
ENGINE=Packages/VimeEngine PYTHON=/path/to/python-with-numpy bash Scripts/Semantic/build.sh
```

`ENGINE` must be the pinned revision, built with `swift build --build-tests`.
`Scripts/prepare_engine.sh` puts that revision at `Packages/VimeEngine`.
On an M-series Mac the run takes under a minute.

## Steps

1. `words.py` lists every Han word of two or more characters in
   `Scripts/rime_collocations.txt` and `rime_collocations_web.txt`, most
   frequent first: 23,293 words. Their sources are in each file's header.
2. `Extract.swift` asks VimeML for each word's next-token log probabilities
   over the first 1024 ordinary tokens, after `<bos>` and the word.
3. `build_table.py` does the rest:
   - It renormalizes the 1024 values.
   - It centres them on the mean of `fit.txt`, a fixed public set of 498
     words.
   - It projects them on that set's first 64 principal directions and scales
     each row to unit length.
   - It quantizes each row to Int8, with a Float32 scale per row.
   - It writes the rows in FNV-1a hash order, behind a 64-byte `VSEM` header.

These are the steps of the P2.3b research table. The output from this script
matched that table byte for byte, header aside.

## What is stored on the device

The profile in the keyboard preferences (`m8.semantic.profile.v1`) holds two
64-number sums, counts and a day number. It holds no words.

- **Cold start.** Nothing is nominated until 8 words have been learned.
- **Daily cap.** Each day counts once, at most as much as a day of 8 words.
- **Decay.** Older days fade with a 30-day half-life.
- **Clearing.** A learning reset clears the profile. So does the clear button,
  which leaves all other learning alone.
- **Backups.** Settings backups neither include the profile nor restore it.

The daily cap and the half-life are conservative defaults. They have not been
tuned on data.
