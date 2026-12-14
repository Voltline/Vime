#pragma once
#include "presentation.hpp"

namespace vime {
// The input buffer has already bounded the integer to 16 digits and the
// fraction to two. Keep the original string for the literal alternative.
inline std::string yuan_amount(std::string_view value, bool traditional) {
    const auto dot = value.find('.');
    const auto integer = value.substr(0, dot);
    const auto fraction = dot == value.npos ? std::string_view{} : value.substr(dot + 1);
    if (integer.empty() || integer.size() > 16 || fraction.size() > 2 ||
        integer.find_first_not_of("0123456789") != value.npos ||
        fraction.find_first_not_of("0123456789") != value.npos) return {};
    auto digits = traditional ? U"零壹貳參肆伍陸柒捌玖" : U"零壹贰叁肆伍陆柒捌玖";
    auto groups = traditional ? U"萬億兆" : U"万亿兆";
    std::u32string result;
    bool gap = false, in_group = false;
    for (size_t i = 0; i < integer.size(); ++i) {
        const auto power = integer.size() - i - 1, place = power % 4;
        const int d = integer[i] - '0';
        if (!d) {
            if (!result.empty() && (in_group || place == 3)) gap = true;
        } else {
            if (gap) result += U'零';
            gap = false;
            in_group = true;
            result += digits[d];
            if (place) result += U"拾佰仟"[place - 1];
        }
        if (!place && in_group) {
            if (power) result += groups[power / 4 - 1];
            in_group = gap = false;
        }
    }
    int jiao = fraction.empty() ? 0 : fraction[0] - '0';
    int fen = fraction.size() < 2 ? 0 : fraction[1] - '0';
    if (result.empty() && !jiao && !fen) result += U'零';
    if (!result.empty()) result += traditional ? U'圓' : U'元';
    if (jiao) {
        result += digits[jiao];
        result += U'角';
    } else if (fen && !result.empty()) result += U'零';
    if (fen) {
        result += digits[fen];
        result += U'分';
    } else result += U'整';
    return encode(result);
}

// Keep the underlying Chinese composition intact until the suffix is
// committed. Removing its last digit exposes the original syllable locks.
struct NumericTail {
    std::string keys;
    uint64_t revision = 0;
    bool amount = false;
    bool active() const { return !keys.empty(); }
    bool accepts_dot() const { return active() && amount && keys.find('.') == keys.npos; }
    bool append(vime_session *session, uint32_t layout, std::string_view input) {
        if (input.empty() || layout == VIME_NINE_KEY) return false;
        bool digits = input.find_first_not_of("0123456789") == input.npos;
        if (!active()) {
            if (!digits || !*vime_preedit(session)) return false;
            amount = layout == VIME_ZH && chinese_literal(session) == "v";
        }
        if (amount) {
            if (input == "。") input = ".";
            auto dot = keys.find('.');
            if (input == ".") {
                if (!accepts_dot()) return false;
            } else if (!digits || (dot == keys.npos ? keys.size() + input.size() > 16
                                   : keys.size() - dot - 1 + input.size() > 2)) return false;
        } else if (!digits && input.find_first_not_of(
            "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") != input.npos) return false;
        keys += input;
        revision = refresh_candidates(session);
        return true;
    }
    std::string display(vime_session *session) const { return chinese_literal(session) + keys; }
    std::string literal(vime_session *session) const { return amount ? keys : display(session); }
    std::vector<std::string> choices(vime_session *session, bool traditional) const {
        if (amount) return {yuan_amount(keys, traditional), keys};
        return {display(session)};
    }
};
} // namespace vime
