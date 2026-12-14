#pragma once
#include "dictionary.hpp"

namespace vime {
// Input is already validated UTF-8. No allocation in the public getter.
inline uint32_t utf16_length(std::string_view value) {
    uint32_t count = 0;
    for (unsigned char c : value) {
        if ((c & 0xc0) != 0x80) count += c >= 0xf0 ? 2 : 1;
    }
    return count;
}

// An explicit separator is an input key. A space added by the renderer
// belongs to neither syllable: both edges address the same raw boundary.
struct Caret {
    struct Stop { uint32_t first, last; bool legal = true; };
    std::vector<Stop> stops;
    std::string prefix, display, original;
    size_t index = 0;
    uint32_t offset = 0;

    explicit Caret(std::string selected) : prefix(std::move(selected)), display(prefix) {
        auto first = utf16_length(prefix);
        stops.push_back({first, first});
    }

    void separate() {
        display += ' ';
        ++stops.back().last;
    }

    void literal(std::string_view scalar) {
        display += scalar;
        auto end = stops.back().last + utf16_length(scalar);
        stops.push_back({end, end});
    }

    void syllable(std::string_view text, size_t keys, bool by_letter) {
        const auto start = stops.back().last;
        const auto end = start + utf16_length(text);
        display += text;
        for (size_t i = 1; i < keys; ++i) {
            auto pos = start + uint32_t((end - start) * i / keys);
            stops.push_back({pos, pos, by_letter});
        }
        stops.push_back({end, end});
    }

    void place(size_t i) {
        index = i;
        offset = stops[i].first;
    }

    size_t nearest(uint32_t &requested) const {
        requested = std::clamp(requested, stops.front().first, stops.back().last);
        if (requested == stops.back().last) return stops.size() - 1;
        // At most 128 keys. Keep the earlier legal stop on equal distance,
        // matching min(by:) in ChineseInputSession.moveCaret.
        uint32_t distance = UINT32_MAX, chosen = 0;
        size_t key = 0;
        for (size_t i = 0; i < stops.size(); ++i) {
            if (!stops[i].legal) continue;
            const auto pos = std::clamp(requested, stops[i].first, stops[i].last);
            const auto delta = requested > pos ? requested - pos : pos - requested;
            if (delta < distance) {
                distance = delta;
                chosen = pos;
                key = i;
            }
        }
        requested = chosen;
        return key;
    }
};
} // namespace vime
