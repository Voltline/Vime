#pragma once
#include "dictionary.hpp"

namespace vime {
class Personal;

struct KanaInput {
    std::u32string keys;
    std::u32string kana;
    std::string display;
    // Index 0 is the empty path. A zero inside a sequence means cutting
    // there would split one romaji unit, e.g. between き and ょ in kyo.
    std::vector<uint32_t> ends{0};
};

struct JapaneseChoice {
    std::string text;
    std::string reading;
    uint32_t flags;
    uint32_t cost;
    size_t rank;
};
struct JapaneseCorrectionMeta {
    std::string reading;
    std::string roman;
    std::string kind{"phonetic"};
    uint32_t range_offset = 0;
    uint32_t range_length = 0;
    bool roman_unit = false;
    double error_cost = 1.0;
};
struct JapaneseCorrection {
    std::string text;
    std::string reading;
    uint32_t cost;
    bool leads;
    JapaneseCorrectionMeta meta{};
};
inline bool japanese_digit(char32_t c) {
    return (c >= U'0' && c <= U'9') || (c >= U'０' && c <= U'９');
}
inline bool japanese_symbol(char32_t c) {
    switch (c) {
    case U'、': case U'，': case U'。': case U'．': case U'・':
    case U'「': case U'」': case U'〜': case U'ー': case U'！':
    case U'？': case U'…': case U'@': case U'+': case U'.':
    case U'\'': case U',': case U':': case U'%': case U'/':
    case U'：': case U'％': case U'／':
        return true;
    default:
        return false;
    }
}
std::vector<std::string> number_forms(std::u32string_view keys);
bool valid_date(uint32_t date);
std::string to_halfwidth_katakana(std::u32string_view kana);
std::string to_fullwidth_ascii(std::u32string_view keys);
std::vector<std::u32string> n_reading_alternatives(const KanaInput &input);
bool slice_kana_input(const KanaInput &input, uint32_t consumed_keys, KanaInput &out);
std::vector<JapaneseChoice> supplemental(const Dictionary &dict, const KanaInput &input,
                                         uint32_t options, uint32_t date);
std::vector<JapaneseChoice> supplemental_prefix(const Dictionary &dict, const KanaInput &input,
                                                uint32_t consumed_keys, uint32_t options,
                                                uint32_t date, bool pinyin_context = false);
std::vector<std::pair<JapaneseChoice, uint32_t>> pinyin_prefix_choices(const Dictionary &dict,
                                                                       const KanaInput &input,
                                                                       uint32_t options,
                                                                       bool pinyin_context = false);
std::vector<JapaneseCorrection> japanese_corrections(const Dictionary &dict, const KanaInput &input,
                                                     bool has_exact_lexical, double original_quality,
                                                     const Personal *store = nullptr);
bool transcribe(KanaInput &input, bool romaji);
// The keys left after deleting the last kana shown. Romaji still being
// typed loses one letter; a finished kana goes whole, the rest of its
// unit kept as kana (きょ to き, って to っ).
std::u32string backspace_keys(const KanaInput &input, bool romaji);
} // namespace vime
