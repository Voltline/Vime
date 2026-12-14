# Native engine parity table

Paused on 2026-12-14. Local work stops here; the remaining work continues remotely.

## What it is

`Tests/UIKit/Regression/NativeParityScenarioTests.swift` replays scenarios from
`Tests/UIKit/Resources/NativeParity/*.parity` on the old sessions (Rime /
azooKey / Korean) and on `NativeInputSession`. Each scenario is transcribed from
an old session test and names it in its header. Only user-visible behaviour is
checked: text written, marked text, candidates, syllable rail, composing state.

- The old engine must pass every scenario. A failure there means the
  transcription is wrong, and the test fails.
- Native results are reported, not asserted: `PARITY` lines in the log, plus a
  Markdown table written to `VIME_PARITY_OUT`.
- The DSL is documented in the test file's header comment.

Run (simulator, about 15 min for everything):

    TEST_RUNNER_VIME_PARITY_ONLY='*' \
    TEST_RUNNER_VIME_PARITY_OUT=/tmp/parity.md \
    Scripts/test.sh NativeParityScenarioTests

`VIME_PARITY_ONLY` also takes comma-separated id prefixes (`py,sp`).

## Status

Last run: [Results-2026-12-14.md](Results-2026-12-14.md). It covers the Chinese
files only (126 scenarios). Of the 124 that the old engine passed, 73 also pass
on native and 51 fail.

The old engine failed cj-02 and cj-03 because those scenarios did not wait for
suggestions. A `waitsuggest` step was added to them and to the wubi and
jyutping suggestion scenarios; this has not been rerun yet.

Not yet run at all, and the harness changes they need have not been compiled
yet (only syntax-checked):

- `ja-core.parity`, `ja-segment.parity` and `ja-preedit.parity`: 71 scenarios
  (romaji, live conversion, segments, ↩ undo, the readings of n, punctuation,
  selection reconversion).
- The new steps and checks: reconvertsel, hostinsert, dismiss, =composition,
  =reconvertible, =before, punctuation setting. `leftContextProvider` is now set
  from the simulated document for every scenario.

Check the first run of these for transcription mistakes on the old engine
before reading the native column.

## Native failures by area (Chinese run)

Some of these may come from the harness rather than the engine (for example
the English toggle cases py-35 to py-38). Confirm each one with the host repl
before fixing.

- **Shape codes (cangjie, quick, wubi):**
  - the preedit shows letters, not radicals;
  - no auto-commit on the 4th or 5th code;
  - quick space with no match still lists sentences;
  - the z+pinyin lookup is missing;
  - `v1` does not show as 女.
- **Shuangpin:**
  - most schemes return nothing (pyjj, the ü-key aliases jv/jy, yvyj);
  - github is not offered as a word;
  - a lone key does not show its initial (`zhong sh`);
  - mspy `;` alone keeps composing.
- **Bopomofo:**
  - no syllable gaps in the preedit;
  - initials abbreviation (ㄓㄍ → 中国) is missing;
  - Taiwan phrasing is missing (軟體).
- **Full pinyin:**
  - spelling corrections are offered on correct or unfinished input
    (nihaom, zhongg, shenme, woxiangshuo), and corrections can rank first;
  - corrections are missing where the old engine found them (maoai → 貌似);
  - English words inside sentences (vime) are split into pinyin (vi么);
  - after a chosen prefix the rest is wrong (pick 我现在 is not offered);
  - a mid-sentence capital word can lose the top spot (Vime打字 vs 搭子);
  - after picking 你好 from nihaoma, 吗 is not the top candidate;
  - after punctuation, `!` is lost;
  - digits after a partial pick drop a letter (我正在eshi123);
  - the English toggle drops the composition.
- **Nine-key:**
  - the raw text after picking a syllable differs;
  - two-character words are missing from 94.
- **Jyutping:** no suggestions after a commit.

Also still open: Codex audit items 40–46 and the earlier open items (02, 03–04,
06–11, 13, 16–17, 21, 28, 38, 39). See
`Vime-Native-Audit-2026-12-14.md` (kept outside the repository).

## Still to transcribe

- Chinese:
  - ChineseMixedInputTests;
  - ChineseSpecialConversionsTests;
  - ChinesePreeditCaretTests;
  - ChineseCandidateCharacterTests;
  - ChineseSentenceCorrectionTests;
  - KeyboardLanguageSwitchTests;
  - the Chinese half of KeyboardReconversionTests.
- Japanese:
  - KeyboardNativeFeaturesTests;
  - KatakanaEnglishTests;
  - JapaneseNumberFormsTests;
  - KeyboardCorrectionTests;
  - the async half of KeyboardLiveConversionTests.
- Korean:
  - KoreanInputSessionTests;
  - KoreanEnglishMixedTests;
  - CheonjiinTests.
