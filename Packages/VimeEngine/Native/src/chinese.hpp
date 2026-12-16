#pragma once
#include "dictionary.hpp"

namespace vime {
bool chinese_layout(uint32_t language);
std::string convert(const Dictionary &dict, std::string_view text, uint32_t script);
struct RetypeResult {
    std::string keys;
    uint64_t cost = 0;
    uint32_t words = 0;
};
RetypeResult retype_scored(const Dictionary &dict, uint32_t language, std::string_view text, bool reading = false);
std::string retype(const Dictionary &dict, uint32_t language, std::string_view text, bool reading = false);
struct SyllableTypo {
    std::string_view canonical;
    uint8_t tier;
};
struct FuzzySyllable {
    std::string_view syllable;
    uint32_t penalty;
};
constexpr uint32_t fuzzy_mask = VIME_FUZZY | VIME_FUZZY_RETROFLEX | VIME_FUZZY_NASAL | VIME_FUZZY_INITIALS;
std::string canonical_mandarin_syllable(std::string_view input);
bool is_valid_mandarin_spelling(std::string_view input);
std::span<const SyllableTypo> lookup_syllable_typo(std::string_view key);
std::vector<FuzzySyllable> mandarin_syllable_fuzzy(std::string_view canonical, uint32_t options);
// Match e.g. ni+h or n+hao against the existing initials index.
void lookup_mixed_initials(const Dictionary &dict, std::string_view keys, uint64_t required,
                           const Dictionary::Visitor &visit, std::span<uint64_t> absent = {});
struct Correction {
    Word word;
    uint32_t penalty;
};
std::vector<Correction> fuzzy(const Dictionary &dict, std::string_view input, uint32_t options);
std::string_view qwerty_neighbors(char key);
std::vector<Correction> corrections(const Dictionary &dict, std::string_view input, bool allow_drop_last = true);
} // namespace vime
