#pragma once
#include "mandarin.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cctype>
#include <string>
#include <string_view>
#include <unordered_set>
#include <vector>

namespace vime::pinyin {
inline bool has_vowel(std::string_view s) {
    return s.find_first_of("aeiouv") != s.npos;
}

inline std::string strip_breaks(std::string_view input) {
    std::string out;
    out.reserve(input.size());
    for (char ch : input) if (ch != '\'') out += ch;
    return out;
}

inline bool lower_pinyin(std::string_view input) {
    if (input.empty()) return false;
    bool has_letter = false;
    for (char ch : input) {
        if (ch == '\'') continue;
        if (ch < 'a' || ch > 'z') return false;
        has_letter = true;
    }
    return has_letter;
}

inline std::vector<std::string> exact_leading(std::string_view raw) {
    auto letters = strip_breaks(raw);
    if (letters.empty()) return {};
    for (char ch : letters) if (ch < 'a' || ch > 'z') return {};
    const auto &valid = mandarin_syllables();
    const bool lone_vowel_word = letters.size() >= 2 &&
        (letters[0] == 'a' || letters[0] == 'e' || letters[0] == 'o') && valid.contains(letters);
    std::vector<std::string> result;
    const size_t max_len = std::min<size_t>(6, letters.size());
    for (size_t len = max_len; len >= 1; --len) {
        auto piece = std::string_view(letters).substr(0, len);
        if (!valid.contains(piece) || !has_vowel(piece)) continue;
        if (len < letters.size() && !lone_vowel_word &&
            (letters[len] == 'i' || letters[len] == 'u' || letters[len] == 'v')) continue;
        result.emplace_back(piece);
    }
    return result;
}

inline std::string first_preedit_syllable(std::string_view preedit) {
    auto skip_sep = [](std::string_view &sv) {
        while (!sv.empty()) {
            if (sv.front() == ' ' || sv.front() == '\'') sv.remove_prefix(1);
            else if (sv.starts_with("\xE2\x80\x86")) sv.remove_prefix(3);
            else break;
        }
    };
    skip_sep(preedit);
    size_t end = 0;
    while (end < preedit.size()) {
        if (preedit[end] == ' ' || preedit[end] == '\'' || preedit.substr(end).starts_with("\xE2\x80\x86")) break;
        ++end;
    }
    if (end == 0) return {};
    auto token = preedit.substr(0, end);
    for (char ch : token) if (ch < 'a' || ch > 'z') return {};
    return std::string(token);
}

inline const std::array<std::string, 26> &qwerty_neighbours() {
    static const auto table = [] {
        struct Pos { double x, y; };
        std::array<Pos, 26> pos{};
        const struct { std::string_view keys; double row, inset; } rows[] = {
            {"qwertyuiop", 0.0, 0.0}, {"asdfghjkl", 1.0, 0.5}, {"zxcvbnm", 2.0, 1.4}
        };
        for (const auto &r : rows)
            for (size_t i = 0; i < r.keys.size(); ++i)
                pos[size_t(r.keys[i] - 'a')] = {double(i) + r.inset, r.row};
        std::array<std::string, 26> out{};
        for (int a = 0; a < 26; ++a) {
            std::vector<std::pair<double, char>> near;
            for (int b = 0; b < 26; ++b) {
                if (a == b) continue;
                double d = std::hypot(pos[b].x - pos[a].x, pos[b].y - pos[a].y);
                if (d > 0.0 && d <= 1.25) near.push_back({d, char('a' + b)});
            }
            std::sort(near.begin(), near.end(), [](auto x, auto y) {
                return x.first == y.first ? x.second < y.second : x.first < y.first;
            });
            for (auto &[_, ch] : near) out[a] += ch;
        }
        return out;
    }();
    return table;
}

inline std::vector<std::string> corrected_leading(std::string_view syllable,
                                                  const std::vector<std::string> &excluding,
                                                  size_t limit = 4) {
    std::vector<std::string> found;
    std::unordered_set<std::string> seen(excluding.begin(), excluding.end());
    seen.emplace(syllable);
    const auto &valid = mandarin_syllables();
    auto add = [&](std::string spelling) {
        if (found.size() >= limit || !valid.contains(spelling) || !has_vowel(spelling)) return;
        if (seen.insert(spelling).second) found.push_back(std::move(spelling));
    };

    static constexpr struct { std::string_view from; std::string_view to1, to2; } fuzzy_initials[] = {
        {"zh", "z", ""}, {"z", "zh", ""}, {"ch", "c", ""}, {"c", "ch", ""}, {"sh", "s", ""}, {"s", "sh", ""},
        {"n", "l", ""}, {"l", "n", "r"}, {"r", "l", ""}, {"f", "h", ""}, {"h", "f", ""}
    };
    std::string_view initial;
    if (syllable.starts_with("zh") || syllable.starts_with("ch") || syllable.starts_with("sh"))
        initial = syllable.substr(0, 2);
    else if (!syllable.empty()) initial = syllable.substr(0, 1);
    for (const auto &entry : fuzzy_initials) {
        if (entry.from != initial) continue;
        auto rest = syllable.substr(initial.size());
        add(std::string(entry.to1) + std::string(rest));
        if (!entry.to2.empty()) add(std::string(entry.to2) + std::string(rest));
    }
    for (auto [long_f, short_f] : {std::pair{"ang", "an"}, {"eng", "en"}, {"ing", "in"}}) {
        if (syllable.ends_with(long_f)) add(std::string(syllable.substr(0, syllable.size() - 1)));
        else if (syllable.ends_with(short_f)) add(std::string(syllable) + "g");
    }

    const auto &neighbours = qwerty_neighbours();
    struct Swap { size_t rank; size_t order; std::string spelling; };
    std::vector<Swap> swaps;
    for (size_t i = 0; i < syllable.size(); ++i) {
        char ch = syllable[i];
        if (ch < 'a' || ch > 'z') continue;
        const auto &near = neighbours[size_t(ch - 'a')];
        for (size_t rank = 0; rank < near.size(); ++rank) {
            std::string changed(syllable);
            changed[i] = near[rank];
            swaps.push_back({rank, swaps.size(), std::move(changed)});
        }
    }
    std::sort(swaps.begin(), swaps.end(), [](const Swap &a, const Swap &b) {
        return a.rank == b.rank ? a.order < b.order : a.rank < b.rank;
    });
    for (auto &swap : swaps) add(std::move(swap.spelling));
    return found;
}

inline std::string replace_leading(std::string_view input, size_t count, std::string_view replacement) {
    size_t i = 0;
    size_t remaining = count;
    while (remaining > 0 && i < input.size()) {
        if (input[i] != '\'') --remaining;
        ++i;
    }
    while (i < input.size() && input[i] == '\'') ++i;
    auto rest = input.substr(i);
    if (rest.empty()) return std::string(replacement);
    return std::string(replacement) + "'" + std::string(rest);
}
} // namespace vime::pinyin
