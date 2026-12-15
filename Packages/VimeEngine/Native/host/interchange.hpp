#pragma once
#include "exclusions.hpp"
#include "registry.hpp"

namespace vime {
inline std::string utf16(std::string_view bytes, bool little, bool terminated = false) {
    if (bytes.size() % 2) throw VIME_INVALID_INPUT;
    std::u32string chars;
    uint32_t high = 0;
    for (size_t i = 0; i < bytes.size(); i += 2) {
        uint32_t scalar = uint8_t(bytes[i + !little]) | uint32_t(uint8_t(bytes[i + little])) << 8;
        if (!scalar && terminated) break;
        if (!scalar) throw VIME_INVALID_INPUT;
        if (high) {
            if (scalar < 0xdc00 || scalar > 0xdfff) throw VIME_INVALID_INPUT;
            scalar = (high - 0xd800) * 1024 + scalar - 0xdc00 + 0x10000;
            high = 0;
        } else if (scalar >= 0xd800 && scalar <= 0xdbff) {
            high = scalar;
            continue;
        } else if (scalar >= 0xdc00 && scalar <= 0xdfff) throw VIME_INVALID_INPUT;
        chars += scalar;
    }
    if (high) throw VIME_INVALID_INPUT;
    return encode(chars);
}

inline std::string decode_document(std::string_view bytes) {
    if (bytes.starts_with("\xFF\xFE")) return utf16(bytes.substr(2), true);
    if (bytes.starts_with("\xFE\xFF")) return utf16(bytes.substr(2), false);
    if (bytes.starts_with("\xEF\xBB\xBF")) bytes.remove_prefix(3);
    std::string checked(bytes);
    for (auto &c : checked) if (c == '\r' || c == '\n' || c == '\t') c = ' ';
    std::u32string valid;
    if (!decode(checked, valid)) throw VIME_INVALID_INPUT;
    return std::string(bytes);
}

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
            for (unsigned i = 0; i < same && total < 50000; ++i, ++total) {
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
                if (!rows.emplace(PersonalKey{VIME_ZH, key, reading, value, VIME_LEARNED},
                                  PersonalValue{1, 0}).second) ++skipped;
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
