#pragma once
#include "chinese.hpp"
#include "exclusions.hpp"
#include "json.hpp"
#include "personal.hpp"
#include "presentation.hpp"
#include <charconv>
#include <optional>

namespace vime {
inline constexpr std::string_view alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
inline std::string base64(std::string_view bytes) {
    std::string out;
    out.reserve((bytes.size() + 2) / 3 * 4);
    uint32_t value = 0;
    int bits = 0;
    for (unsigned char byte : bytes) {
        value = (value << 8) | byte;
        bits += 8;
        while (bits >= 6) {
            bits -= 6;
            out += alphabet[(value >> bits) & 63];
        }
    }
    if (bits) out += alphabet[(value << (6 - bits)) & 63];
    while (out.size() % 4) out += '=';
    return out;
}
inline std::string unbase64(std::string_view data, size_t limit) {
    if (data.size() % 4 || data.size() > (limit + 2) / 3 * 4) throw VIME_INVALID_INPUT;
    if (data.ends_with('=')) data.remove_suffix(1);
    if (data.ends_with('=')) data.remove_suffix(1);
    std::string out;
    uint32_t value = 0;
    int bits = 0;
    for (char ch : data) {
        auto pos = alphabet.find(ch);
        if (pos == alphabet.npos) throw VIME_INVALID_INPUT;
        value = (value << 6) | uint32_t(pos);
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            out += char(value >> bits);
        }
    }
    if ((value & ((1u << bits) - 1)) || out.size() > limit) throw VIME_INVALID_INPUT;
    return out;
}

inline std::string_view trimmed(std::string_view s) {
    auto first = s.find_first_not_of(" \r\t");
    if (first == s.npos) return {};
    return s.substr(first, s.find_last_not_of(" \r\t") - first + 1);
}

inline std::string_view take_field(std::string_view &row, char sep) {
    auto field = row.substr(0, row.find(sep));
    row.remove_prefix(std::min(row.size(), field.size() + 1));
    return field;
}

inline std::string spelling(std::string_view reading, bool initials = false) {
    std::string out;
    bool start = true;
    for (char ch : reading) {
        if (ch != ' ' && (start || !initials)) out += ch;
        start = ch == ' ';
    }
    return out;
}

inline std::string import_learned(Personal &store, const vime_dictionary *dictionary, std::string_view encoded,
                                  const ExclusionList *exclusions = nullptr) {
    auto bytes = unbase64(encoded, 4 * 1024 * 1024);
    std::string_view source = bytes;
    if (source.starts_with("\xEF\xBB\xBF")) source.remove_prefix(3);
    unsigned added = 0, skipped = 0;
    PersonalWords rows;
    while (!source.empty()) {
        auto line = take_field(source, '\n');
        if (trimmed(line).empty() || trimmed(line).starts_with('#')) continue;
        auto surface = trimmed(take_field(line, '\t'));
        auto reading = normalize_pinyin(dictionary, trimmed(take_field(line, '\t')));
        auto number = trimmed(take_field(line, '\t'));
        unsigned count = 1;
        std::u32string scalars;
        bool valid = !surface.empty() && !reading.empty() && decode(surface, scalars) && scalars.size() <= 64;
        if (!number.empty()) {
            auto end = number.data() + number.size();
            auto parsed = std::from_chars(number.data(), end, count);
            valid = valid && parsed.ec == std::errc{} && parsed.ptr == end && count;
        }
        const bool excluded = exclusions &&
            (exclusions->matches(surface) ||
             (dictionary && exclusions->matches(convert_script(dictionary, surface, VIME_SIMPLIFIED))));
        if (!valid || excluded) { ++skipped; continue; }
        auto &row = rows[{VIME_ZH, spelling(reading), reading, std::string(surface), VIME_LEARNED}];
        row.count = std::max(row.count, std::min(1000u, count));
    }
    if (rows.empty()) throw VIME_INVALID_INPUT;
    auto status = store.edit([&](PersonalWords &words) {
        for (auto &[key, row] : rows) {
            auto &target = words[key];
            if (row.count > target.count) { target = row; ++added; }
            else ++skipped;
        }
        return VIME_OK;
    });
    if (status != VIME_OK) throw status;
    return "{\"added\":" + std::to_string(added) + ",\"skipped\":" + std::to_string(skipped) + "}";
}

struct LearnedRequest {
    std::string operation, language, text, reading, data;
    bool matches(const PersonalKey &k) const {
        return k.kind == VIME_LEARNED && (language == "all" || (language == "zh" && chinese_layout(k.language)) ||
            (language == "ja" && k.language == VIME_JA) || (language == "ko" && k.language == VIME_KOREAN));
    }

    std::string run(Personal &store, const vime_dictionary *dictionary,
                    bool ja_ready = false, bool zh_ready = false,
                    const ExclusionList *exclusions = nullptr) const {
        if (language == "zh" && operation == "import") return import_learned(store, dictionary, data, exclusions);
        if (language != "zh" && language != "ja" && language != "ko" &&
            !(language == "all" && (operation == "summary" || operation == "clear"))) throw VIME_INVALID_INPUT;
        if (operation == "clear" || operation == "forget") {
            auto status = store.edit([&](PersonalWords &words) -> vime_status {
                auto n = std::erase_if(words, [&](const auto &item) {
                    auto &k = item.first;
                    return matches(k) && (operation == "clear" ||
                        (k.text == text && (language == "ko" ? (reading.empty() || k.reading == reading) : k.reading == reading)));
                });
                return n || operation == "clear" ? VIME_OK : VIME_STALE;
            });
            if (status != VIME_OK) throw status;
            return "{\"ok\":true}";
        }

        // Distinct key encodings can refer to the same visible word.
        using Row = std::tuple<uint32_t, std::string_view, std::string_view>;
        std::map<Row, uint64_t> rows;
        std::set<Row> registered;
        for (const auto &[key, value] : store.words()) {
            auto lang = chinese_layout(key.language) ? uint32_t(VIME_ZH) : key.language;
            Row row{lang, key.text, lang == VIME_KOREAN ? std::string_view{} : std::string_view(key.reading)};
            if (matches(key) && (lang == VIME_ZH || lang == VIME_JA || lang == VIME_KOREAN))
                rows[row] += value.count;
            if (key.kind != VIME_LEARNED && (lang == VIME_ZH || lang == VIME_JA)) registered.insert(row);
        }
        if (operation == "summary")
            return "{\"dictionary\":" + std::to_string(registered.size()) + ",\"learned\":" + std::to_string(rows.size())
                + ",\"paused\":false,\"ja\":" + (ja_ready ? "true" : "false")
                + ",\"zh\":" + (zh_ready ? "true" : "false") + "}";
        if (operation != "list" && operation != "export") throw VIME_INVALID_INPUT;
        std::string output;
        if (operation == "export" && language == "zh") output = "# Rime user dictionary export\n";
        std::vector<decltype(rows)::const_iterator> order;
        for (auto it = rows.begin(); it != rows.end(); ++it) order.push_back(it);
        std::stable_sort(order.begin(), order.end(), [](auto a, auto b) { return a->second > b->second; });
        for (auto it : order) {
            auto &[lang, word, pronunciation] = it->first;
            if (operation == "list") {
                add(output, "{\"text\":" + quote(word) + ",\"reading\":" + quote(pronunciation)
                            + ",\"count\":" + std::to_string(it->second) + "}");
            } else {
                output += word;
                output += '\t';
                if (lang != VIME_KOREAN) {
                    if (lang == VIME_JA) {
                        std::u32string kana;
                        decode(pronunciation, kana);
                        for (auto &c : kana) if (c >= U'ァ' && c <= U'ヶ') c -= 0x60;
                        output += encode(kana);
                    } else output += pronunciation;
                    output += '\t';
                }
                output += std::to_string(it->second) + '\n';
            }
        }
        if (operation == "list") return "{\"entries\":[" + output + "]}";
        return "{\"data\":" + quote(base64(output)) + "}";
    }
};
} // namespace vime
