# Upstream sources

Copied by `Scripts/vendor_rime.py`; do not edit files under `Sources/CRime/vendor`.
Five changes to upstream code are applied by the script: a learning filter
hook in `librime/src/rime/gear/memory.cc`; in
`librime/src/rime/gear/script_translator.cc`, how spelling corrections rank
(`patch_corrections`) and which committed sentences are learned whole
(`patch_sentence_learning`); and in `librime/src/rime/dict/dictionary.cc`,
spelling penalties past a phrase's third syllable
(`patch_extra_code_credibility`) and the order of a table lookup's first
candidate (`patch_lookup_words_order`).

| Project | Commit | License |
| --- | --- | --- |
| [librime](https://github.com/rime/librime) | `2bae6b59b5ebbf2a8af7ffae5b22fbf090f91841 2026-11-05` | BSD-3-Clause |
| [yaml-cpp](https://github.com/jbeder/yaml-cpp) | `56e3bb550c91fd7005566f19c079cb7a503223cf 2026-02-04` | MIT |
| [leveldb](https://github.com/google/leveldb) | `bb74ef739973a70ca9f0d90788a1da89b788c0ad 2026-10-08` | BSD-3-Clause |
| [marisa-trie](https://github.com/s-yata/marisa-trie) | `3e87d53b78e15f2f43783d5e376561a8c9722051 2025-07-20` | BSD-2-Clause or LGPL-2.1+ |
| [mirtlecn/rime-radical-pinyin](https://github.com/mirtlecn/rime-radical-pinyin) `radical_pinyin.dict.yaml` | `87e73d7182916f3db9dbc0b6a4d18a78a775b298 2026-06-18` | GPL-3.0 | 拆字: characters by their components' pinyin, typed after `u` (`vime_radical`) |
| [OpenCC](https://github.com/BYVoid/OpenCC) | `025f371dc76b598d77384fbdab90c937471844d8 2026-08-22` | Apache-2.0 |
| [Boost](https://www.boost.org) headers (1025 files) | 1.90 | BSL-1.0 |

## Dictionary data

`Scripts/build_rime_data.sh` generates the Chinese and English dictionaries
with `Scripts/build_rime_dicts.py` and compiles them into
`Shared/Resources/RimeData.bundle`, whose `SOURCE.txt` records the same pins.
The generated data contains CC BY-SA 4.0 material and is distributed under
CC BY-SA 4.0. Web spam from the Tencent word list (porn and gambling site
names and the like), listed in `Scripts/rime_downweights.txt`, stays typeable
at the lowest word frequency. Newer words, names and terms the sources lack
(such as 原神 and 避坑) are collected for Vime in `Scripts/rime_words.txt`
and rank at least as a fairly common word.

| Source | Pin | License | Used for |
| --- | --- | --- | --- |
| [mozillazg/pinyin-data](https://github.com/mozillazg/pinyin-data) | `fe29ad32bdf352b31a02b9936e537f575432e9a6 2026-11-01` | MIT | readings of the 8105 standard characters |
| [mozillazg/phrase-pinyin-data](https://github.com/mozillazg/phrase-pinyin-data) | `4afa3226ce53c9138b939e83c3bb294dbe0da511 2026-11-01` | MIT | word readings (`pinyin.txt`) |
| [CC-CEDICT](https://cc-cedict.org) via phrase-pinyin-data `cc_cedict.txt` | same commit | CC BY-SA 4.0 | more readings |
| [rime/rime-essay-simp](https://github.com/rime/rime-essay-simp) `essay-zh-hans.txt` | `dc06d4c96ae72ad46b29e3aa824a5d1e8f721fd0 2022-01-14` | LGPL-3.0 | Chinese word counts and the frequency scale |
| [Tencent AI Lab Embedding Corpus](https://ai.tencent.com/ailab/nlp/en/embedding.html) v0.2.0 word list (d200 key file, [Hugging Face mirror](https://huggingface.co/conanyu/tencent-ailab-embedding-zh-d200-v0.2.0-optim)) | revision `26b432a6…`, SHA-256 `9f4de2a6…` | CC BY 3.0 | more words (top 400,000 of two to six characters) and their frequency order |
| 现代汉语常用词表 ([gist by indiejoseph](https://gist.github.com/indiejoseph/eae09c673460aa0b56db)) | revision `ac66c190…`, SHA-256 `8e16b3e1…` | none stated | common words, readings and their order |
| [rspeer/wordfreq](https://github.com/rspeer/wordfreq) data | `912caf64b657478d1dff1138efdc078947d54bb1 2025-01-04` | CC BY-SA 4.0 | English word frequencies |
| [en-wl/wordlist](https://github.com/en-wl/wordlist) (ESDB, formerly SCOWL) | `1e5b7d3a72f47a71da5d28686c1dd4b397178485 2026-06-24` | MIT-like | English words up to size 70 and their casing |
| [Unihan](https://www.unicode.org/Public/18.0.0/ucd/Unihan.zip) `kHanyuPinlu` | Unicode 18.0.0, SHA-256 `4c93ea9c…` | Unicode License V3 | how often each reading of a character occurs |
| [Tatoeba](https://tatoeba.org) Mandarin sentences | export of 2026-11-07, SHA-256 `262a48ca…` | CC BY 2.0 FR | common short phrases such as 好的, counted into `Scripts/rime_collocations.txt` because Tatoeba keeps no old exports |
| [FineWeb2](https://huggingface.co/datasets/HuggingFaceFW/fineweb-2) `cmn_Hani` | counts of 2026-11-30 | ODC-By 1.0 (and the Common Crawl Terms of Use) | two-word phrases such as 的同时 that the dictionary alone types wrong, kept with their frequency in `Scripts/rime_collocations_web.txt` |
| [OpenCC](https://github.com/BYVoid/OpenCC) `STPhrases.txt`, `STCharacters.txt`, `TWPhrases.txt`, `TWVariants.txt`, `TSCharacters.txt` in `OpenCC/` | same commit as the code above | Apache-2.0 | simplified to traditional characters (`s2t.json`, without the regional phrase list), Taiwan phrasing and character forms after it for 注音 (`s2twp.json`), and traditional to simplified characters for 仓颉 and 速成 (`t2s.json`, characters only), compiled to `opencc/*.ocd2`; `HKVariants.txt` and `HKVariantsPhrases.txt` give 粤拼 Hong Kong character forms (`t2hk.json`, without OpenCC's compatibility-ideograph step) |
| [rime/rime-cantonese](https://github.com/rime/rime-cantonese) `jyut6ping3.chars`, `.words`, `.lettered`, `.phrase`, `essay-cantonese.txt` | `259f0e48bba840c3a2e0d117539e96937f3d89bc 2026-08-13` | CC BY 4.0 | 粤拼 characters, words and their frequencies (`Scripts/build_rime_cantonese.py`); of `jyut6ping3.phrase` only the phrases `essay-cantonese` counts, and `jyut6ping3.maps` (ODbL) is left out |
| [rime/rime-wubi](https://github.com/rime/rime-wubi) `wubi86.dict.yaml` | `152a0d3f3efe40cae216d1e3b338242446848d07 2023-10-25` | LGPL-3.0 | 五笔 86 codes and word weights (`Scripts/build_rime_wubi.py`), without its z codes; z and pinyin look characters up in `vime_pinyin` |
