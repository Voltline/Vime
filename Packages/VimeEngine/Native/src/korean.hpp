#pragma once
#include "dictionary.hpp"

namespace vime {
inline constexpr std::string_view qwerty = "qwertyuiopasdfghjklzxcvbnm";
inline constexpr std::u32string_view korean_plain = U"ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔㅁㄴㅇㄹㅎㅗㅓㅏㅣㅋㅌㅊㅍㅠㅜㅡ";
inline constexpr std::u32string_view korean_shift = U"ㅃㅉㄸㄲㅆㅛㅕㅑㅒㅖㅁㄴㅇㄹㅎㅗㅓㅏㅣㅋㅌㅊㅍㅠㅜㅡ";
static_assert(korean_plain.size() == qwerty.size() && korean_shift.size() == qwerty.size());

struct Hangul {
    struct Stroke { char32_t key; uint32_t taps; };
    std::vector<Stroke> strokes;
    bool cycling = false;
    bool active = false;
    std::u32string syllables;
    std::vector<size_t> starts;
    void erase(bool pad);
    std::string display;
    uint32_t count() const;
    bool append(char32_t key, bool pad, uint32_t elapsed);
    std::vector<Suggestion> compose(const Dictionary &dictionary, bool pad, bool allow_english = true);
    static std::string to_english_letters(std::u32string_view jamos);
    static std::string jamo_reading(std::string_view text);
};
} // namespace vime
