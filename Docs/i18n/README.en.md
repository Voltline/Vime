<div align="center">

<img src="../../site/static/logo.svg" width="128" height="128" alt="Vime">

# Vime

[简体中文](../../README.md) | [繁體中文](README.zh-Hant.md) | **English** | [日本語](README.ja.md) | [한국어](README.ko.md)

<a href="https://apps.apple.com/us/app/id6819158776"><img src="https://toolbox.marketingtools.apple.com/api/v2/badges/download-on-the-app-store/black/en-us" width="110" alt="Download on the App Store"></a>

[![TestFlight](https://img.shields.io/badge/TestFlight-join%20the%20beta-0D96F6?logo=apple&logoColor=white)](https://testflight.apple.com/join/uqGa97xg) [![App Store](https://img.shields.io/itunes/v/6819158776?label=App%20Store)](https://apps.apple.com/us/app/id6819158776) ![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue) ![Swift](https://img.shields.io/badge/Swift-UIKit%20%2B%20SwiftUI-orange) ![License](https://img.shields.io/badge/license-GPL--3.0--or--later-green)

</div>

Vime is a fully offline multilingual keyboard for iPhone and iPad that types Japanese, Chinese, Korean and English. Japanese offers a romaji QWERTY layout and a 12-key kana pad, and switches between hiragana, katakana and English at any time. Chinese can be typed with full pinyin, Shuangpin, 9-key pinyin, Wubi, Zhuyin, Cangjie, Quick or Cantonese Jyutping, in Simplified or Traditional characters; Korean uses the 2-Set layout or the Cheonjiin ten-key pad. Kana-kanji conversion is built on the [azooKey](https://github.com/azooKey/AzooKeyKanaKanjiConverter) dictionary engine, and Chinese input on [librime](https://github.com/rime/librime). Japanese and Chinese each have a small on-device Core ML language model that reranks candidates by what you wrote before and suggests the next word after you commit text. Conversion, correction, learning and suggestions all run on your device, and nothing you type is uploaded.

The companion app handles setup, typing practice, appearance and settings. The keyboard extension works in any app that allows third-party keyboards.

## Highlights

### Input

- **Japanese**: full romaji QWERTY or a 12-key kana pad, where you can flick for each kana or tap the same key to cycle through them. Kana appear as you type, and conversion runs in the background without blocking input.
- **English**: a one-tap switch from Japanese, with word completion in the candidate bar. Turn on glide typing to type a word by sliding across its letters.
- **Korean**: 2-Set or Cheonjiin, with word and particle completions, typo correction, next-word suggestions and on-device learning.
- **iPad**: full-size layouts close to the system keyboard, with a number row on the 13-inch iPad.

### Conversion and candidates

- **Smart ranking**: on-device language models reorder Japanese and Chinese candidates using the preceding text. It can be turned off.
- **Whole-sentence and segmented conversion**: expand the candidates to resize the first segment, then confirm one segment at a time.
- **Live Conversion (ライブ変換)** (off by default): the converted text shows as you type, without pressing Space. Turn it on in Settings or in the keyboard's quick settings.
- **Correction candidates**: neighboring-key slips and similar sounds appear as candidates and are only applied when you pick them.
- **Next-word suggestions**: after you commit text, the candidate bar shows likely next words; tap one to keep going.
- **Katakana and English**: turn a katakana loanword into the original English word, or the other way around.
- **Pinyin Lookup in Japanese**: when you don't know a word's Japanese reading, find it by its Mandarin one, e.g. `jiancha` → 検察. Candidates show the kana reading and point out words that mean something different in Chinese.

### Chinese input

- **Pinyin**: full pinyin, Shuangpin (Xiaohe, Ziranma, Microsoft, Sogou, Intelligent ABC, Pinyin Jiajia) or 9-key, with whole-sentence input and initials-only abbreviations. English words can be typed right in the same input.
- **Wubi**: Wubi 86; type z and then pinyin to look up a character you can't break down.
- **Zhuyin, Cangjie and Quick**: Zhuyin on the standard Taiwan layout and Cangjie 5, in Traditional characters by default.
- **Cantonese Jyutping**: type Hong Kong Traditional Cantonese, with or without tones.
- **Pinyin typo correction**: neighboring-key slips, swapped letters, and a missing or extra letter still find the word, and typos within a sentence get corrected candidates too.
- **Fuzzy pinyin**: z/zh, c/ch, s/sh, front and back nasals, and n/l, f/h, r/l can each be turned on.
- **Simplified or Traditional**: tap the 简 / 繁 button on the toolbar to switch.
- **Reconversion**: select up to 30 Chinese characters to pick different characters, or restore the original in one tap.
- **On-device learning**: words you choose rank higher, and a word you delete right after committing it is not remembered. Learned words can be reviewed, deleted, imported and exported.

### Productivity

- **User dictionaries**: one for Japanese and one for Chinese, with import from Google Japanese Input, Microsoft IME, ATOK, macOS and .scel cell dictionaries. Your iOS text replacements work too.
- **Clipboard suggestions** (off by default): newly copied text appears in the candidate bar, and the last 24 hours of history stay on the device only.
- **Text editing panel**: move the cursor with arrow keys, by word or to either end of the line, and paste.
- **Calculator on the number page**: typing `1+1` offers `2` and `1+1=2`.
- **Symbol panel**: categorized symbols, emoji and kaomoji. The symbol column on the number page is customizable.

### Personalization

- **Custom keyboards**: arrange the keys yourself on iPhone, add language switching, and export the layout to share it.
- **Appearance**: built-in themes, plus skins with your own background, key images and colors that you can share. Fonts can be changed separately for keys and the candidate bar.
- **Feel**: drag to resize the keyboard, choose from several key sounds, and adjust the style and strength of haptics.
- **Accessibility**: VoiceOver, the largest accessibility text sizes, Bold Text and Increase Contrast.

The app is available in Simplified Chinese, Traditional Chinese, Japanese, English and Korean. It walks you through turning on the keyboard the first time you open it, and includes typing practice.

## Installation

Vime is [available on the App Store](https://apps.apple.com/us/app/id6819158776). To build it from source instead:

Requires iOS 18 or later and an Xcode version that supports the project's SDK.

1. Open [Vime.xcodeproj](../../Vime.xcodeproj) in Xcode and select the `Vime` scheme. The first build resolves the pinned SwiftPM dependencies; model and tokenizer resources are already in the repository.
2. Before installing on a device, set up signing for the app and the `VimeKeyboard` extension. Both must share the same App Group (currently `group.com.Voltline.Vime`). See the [development guide](../Development.md) (in Chinese).
3. Run the app and follow the setup on the home screen, or add Vime manually under Settings → General → Keyboard → Keyboards → Add New Keyboard.
4. In any text field, long-press the globe key and choose "Vime".

Basic offline typing works without Allow Full Access. Key sounds and haptics, settings shared between the app and keyboard, custom skins and imported fonts, user dictionary sync and clipboard suggestions require it. After changing settings, switch to another keyboard and back so the extension reloads them.

## Basic operations

| Action | Result |
| --- | --- |
| Type romaji | Kana appear immediately; unfinished consonants stay as romaji |
| Kana pad tap / flick | Tap for the あ-column kana, flick for the others; repeat taps cycle through the key |
| `↶` / `゛゜小` / `→` | Step back in the cycle / toggle voiced, semi-voiced and small forms / end the cycle so the same key starts a new kana |
| Space | Start converting; press again for the next candidate. With nothing being typed it inserts a space: half or full width in Japanese mode, as set in Settings, and Shift + Space gives the other |
| Tap a candidate | Commit it; with segments, the rest stays in conversion |
| Expand → `−` / `+` / whole sentence | Resize the first segment or return to the whole sentence; scroll for more |
| Return / 確定 | Commit the selected candidate or the kana as typed; with nothing composed, perform the host app's return action |
| Delete / hold Delete | Delete one character / keep deleting |
| `あ` / `ア`, language key | Switch hiragana/katakana, or Japanese/English |
| Swipe up on the language key | Switch between the languages turned on |
| `简` / `繁` | Switch Simplified/Traditional in Chinese mode |
| Swipe up on a letter, swipe across keys, drag on space | Enter a symbol, move the cursor |
| Number key, emoji key | Open the number page, symbols or emoji |
| Vime logo (top left) | Quick settings: clipboard history, sound and haptics, number layout, live conversion, one-handed keyboard, input language |

Candidate quality depends on the dictionary, the context and the lookup time budget, so not every word or typo will get an ideal result. A macOS version is not available.

## Privacy

- Conversion, correction, ranking, suggestions and learning all happen on the device. Vime contains no networking code and never uploads what you type or copy.
- Learning data, the user dictionary and skins live in the shared App Group container; clipboard history is excluded from system backups.
- See the full [privacy policy](../Guides/Privacy.en.md) (also in [日本語](../Guides/Privacy.ja.md), [简体中文](../Guides/Privacy.md), [繁體中文](../Guides/Privacy.zh-Hant.md) and [한국어](../Guides/Privacy.ko.md)).

## Project layout

| Folder | Contents |
| --- | --- |
| `Vime/` | Companion app (SwiftUI): home, setup, customization, settings and about |
| `Keyboard/` | Keyboard extension entry point, `KeyboardViewController` |
| `Shared/` | Keyboard UI, platform integration and host resources |
| `Packages/VimeEngine/` | Input sessions, candidates, models and shared settings |
| `Tests/` | XCTest suites for the engine, candidates, session, UI components and the extension |
| `Packages/VimeEngine/Dependencies/` | Bundled SentencePiece tokenizer and librime for Chinese input (`VimeRime`) |
| `Scripts/` | Resource generation, model and app resource validation, reproducible test runs |
| `Docs/` | Guides, development workflow and architecture notes (in Chinese) |

## Development

```bash
python3 Scripts/validate_model_resources.py
```

```bash
python3 Scripts/validate_app_resources.py
```

The first validates model manifests, tokenizers and SHA256 checksums. The second checks license notices, privacy policies and that the localization catalog is complete. UI strings live in `Shared/Resources/Localizable.xcstrings`, and new strings need all five languages. The full test workflow (`Scripts/verify_review.sh`), how to verify the real keyboard extension and troubleshooting tips are in the [development guide](../Development.md).

## Documentation

The detailed documentation is written in Chinese.

- [Documentation index](../README.md)
- Usage: [App settings](../Guides/AppSettings.md) · [Custom skins](../Guides/CustomSkins.md) · [User dictionary](../Guides/UserDictionary.md) · [Accessibility](../Guides/Accessibility.md)
- Development: [Project layout](../ProjectLayout.md) · [Development and verification](../Development.md) · [On-device models](../Models/OnDeviceModels.md)
- Architecture: [Input pipeline](../Architecture/InputPipeline.md) · [Candidates and suggestions](../Architecture/Candidates.md) · [Learning and personalization](../Architecture/Personalization.md) · [Input backends](../Architecture/InputBackends.md) · [Emoji rendering](../Architecture/EmojiRendering.md)

## License and acknowledgements

Vime is released under [GPL-3.0-or-later](../../LICENSE), with an additional permission under GPLv3 section 7 that allows distribution through app stores such as the App Store as long as the Corresponding Source is offered; see [LICENSE-EXCEPTION](../../LICENSE-EXCEPTION). Versions before 2026-10-22 were released under GPL-2.0-only. The bundled [VimeML](https://github.com/Voltline/VimeML) Japanese model uses the same license; its training data attribution is in the third-party notices. Kana-kanji conversion uses [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter), and tokenization uses [SentencePiece](https://github.com/google/sentencepiece). Chinese input uses [librime](https://github.com/rime/librime) and [OpenCC](https://github.com/BYVoid/OpenCC); the pinyin dictionary contains CC BY-SA 4.0 data and is distributed under the same license. Licenses, acknowledgements and sources for third-party code and data are in [ThirdPartyNotices.txt](../../Shared/Resources/ThirdPartyNotices.txt), the [SentencePiece LICENSE](../../Packages/VimeEngine/Dependencies/VimeSentencePiece/LICENSE) and the [language resource sources](../../Shared/Resources/LanguageResourceSources.json). The full texts are also available in the app under Settings → About Vime → Open Source Licenses.
