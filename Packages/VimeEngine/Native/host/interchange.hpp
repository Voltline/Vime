#pragma once
#include "exclusions.hpp"
#include "registry.hpp"

namespace vime {
struct CellDictionary {
    std::string_view bytes;
    size_t offset = 0;
    std::string_view take(size_t count) {
        if (offset > bytes.size() || count > bytes.size() - offset) throw VIME_INVALID_INPUT;
        auto part = bytes.substr(offset, count);
        offset += count;
        return part;
    }
    uint32_t u16() {
        auto part = take(2);
        return uint8_t(part[0]) | uint32_t(uint8_t(part[1])) << 8;
    }
    std::string merge(Personal &store, const vime_dictionary *dictionary,
                      const ExclusionList *exclusions = nullptr) {
        if (bytes.size() <= 0x2628 || !bytes.starts_with(std::string_view("\x40\x15\0\0", 4))) throw VIME_INVALID_INPUT;
        auto name = utf16(bytes.substr(0x130, 0x338 - 0x130), true, true);
        size_t start = bytes[4] == 0x45 ? 0x26c4 : 0x2628;
        offset = 0x1540;
        auto n = u16();
        take(2);
        std::map<unsigned, std::string> table;
        for (uint32_t i = 0; i < n; ++i) {
            auto index = u16();
            auto syllable = utf16(take(u16()), true);
            if (offset > start) throw VIME_INVALID_INPUT;
            auto normalized = normalize_pinyin(dictionary, syllable);
            if (!normalized.empty() && normalized.find(' ') == normalized.npos) table[index] = normalized;
        }
        if (table.empty()) throw VIME_INVALID_INPUT;
        offset = start;
        PersonalWords rows;
        size_t skipped = 0, total = 0;
        while (offset < bytes.size() && total < 50000) {
            auto same = u16(), length = u16();
            if (length % 2) throw VIME_INVALID_INPUT;
            if (!same && !length && bytes.find_first_not_of('\0', offset) == bytes.npos) break;
            if (!same || !length) throw VIME_INVALID_INPUT;
            bool valid = length <= 128;
            std::string reading;
            for (size_t i = 0; i < length; i += 2) {
                auto it = table.find(u16());
                if (it == table.end()) valid = false;
                if (valid) {
                    if (!reading.empty()) reading += ' ';
                    reading += it->second;
                }
            }
            auto key = spelling(reading);
            for (unsigned i = 0; i < same && total < 50000; ++i) {
                auto value = utf16(take(u16()), true);
                take(u16()); // per-word metadata
                std::u32string chars;
                const bool excluded = exclusions &&
                    (exclusions->matches(value) ||
                     (dictionary && exclusions->matches(convert_script(dictionary, value, VIME_SIMPLIFIED))));
                if (!valid || key.size() > max_input || !decode(value, chars) || chars.size() != length / 2 ||
                    excluded) {
                    ++skipped;
                    continue;
                }
                if (rows.emplace(PersonalKey{VIME_ZH, key, reading, value, VIME_LEARNED},
                                 PersonalValue{1, 0}).second) {
                    ++total;
                } else {
                    ++skipped;
                }
            }
        }
        if (rows.empty()) throw VIME_INVALID_INPUT;
        size_t added = 0;
        auto status = store.edit([&](PersonalWords &words) {
            for (auto &[key, value] : rows) {
                if (words.emplace(key, value).second) ++added;
                else ++skipped;
            }
            return VIME_OK;
        });
        if (status != VIME_OK) throw status;
        return "{\"name\":" + quote(name) + ",\"added\":" + std::to_string(added)
            + ",\"skipped\":" + std::to_string(skipped) + "}";
    }
};
} // namespace vime
