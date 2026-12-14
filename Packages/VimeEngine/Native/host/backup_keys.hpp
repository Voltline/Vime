#pragma once
#include <algorithm>
#include <iterator>
#include <string_view>

namespace vime {
// Shared with KeyboardPreferences.backupKeys. Excludes device-local data.
inline bool portable_setting(std::string_view key) {
    constexpr std::string_view keys[]{
        "vime.autoCapitalize", "vime.autoPairBrackets", "vime.brandGearBadge",
        "vime.candidateRanking", "vime.chineseDateFormat", "vime.chineseInputEnabled",
        "vime.chineseLanguageModel", "vime.chineseLayout", "vime.chinesePunctuation",
        "vime.chineseRadicalLookup", "vime.chineseTimeFormat", "vime.correctionSpellingHints",
        "vime.customKeyboard", "vime.customKeyboards", "vime.deleteSwipeSwapped",
        "vime.doubleSpacePeriod", "vime.emojiTones", "vime.englishCompletion",
        "vime.englishContractions", "vime.fullWidthSpace", "vime.fuzzyInitials", "vime.fuzzyNasal",
        "vime.fuzzyRetroflex", "vime.glideTyping", "vime.hapticIntensity", "vime.hapticPreset",
        "vime.heightFactor", "vime.inputLanguage", "vime.japaneseFullWidthSymbols",
        "vime.japaneseInputEnabled", "vime.japaneseNumberForms", "vime.japanesePunctuation",
        "vime.kanaLayout", "vime.katakanaEnglish", "vime.keyCornerRadius", "vime.keyLayout",
        "vime.keySound", "vime.koreanEnglish", "vime.koreanInputEnabled", "vime.koreanTenKey",
        "vime.liveConversion", "vime.nineKeyNumbers", "vime.numberSymbols", "vime.oneHanded",
        "vime.phraseSuggestions", "vime.pinyinLookupInJapanese", "vime.previewHold",
        "vime.previews", "vime.prolongedKey", "vime.shuangpinScheme", "vime.sound",
        "vime.taiwanTraditional", "vime.textReplacements", "vime.theme", "vime.toolbarItems",
        "vime.traditionalChinese", "vime.traditionalChineseTraditionalLayouts",
        "vime.undoConversionOnBackspace"
    };
    return std::binary_search(std::begin(keys), std::end(keys), key);
}
} // namespace vime
