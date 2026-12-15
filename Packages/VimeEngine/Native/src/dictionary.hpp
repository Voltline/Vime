#pragma once
#include "vime/vime.h"
#include <algorithm>
#include <compare>
#include <functional>
#include <memory>
#include <span>
#include <string>
#include <string_view>
#include <tuple>
#include <vector>

namespace vime {

constexpr size_t max_input = 128;
constexpr size_t max_reading = 64;
constexpr size_t max_bytes = 256 * 1024 * 1024;
constexpr uint32_t max_words = 4'000'000;
constexpr uint32_t format_version = 4;
constexpr uint32_t legacy_format_version = 3;
constexpr uint32_t v4_block_size = 16;
constexpr uint32_t v4_pool_limit = (1u << 24) - 256;
constexpr uint32_t max_classes = 4096;
constexpr std::string_view language_names[] = {
    "", "zh", "ja", "nineKey", "shuangpin", "bopomofo", "cangjie", "quick", "wubi", "jyutping",
    "s2t", "t2s", "tw", "twvar", "hk", "latin", "initials", "romaji", "jpinyin", "emoji", "jaNext",
    "korean", "cheonjiin", "koNoun", "english", "spCode"
};
constexpr uint32_t language_count = uint32_t(std::size(language_names));

inline bool has_surface_index(uint32_t language) {
    return (language >= VIME_ZH && language <= VIME_JYUTPING) || language == VIME_KOREAN;
}

enum AuxiliaryIndex : uint32_t { s2t = 10, t2s, tw, twvar, hk, latin, initials, jpinyin = 18, emoji, ja_next, ko_noun = 23, sp_code = 25 };
static_assert(language_names[VIME_KOREAN] == "korean");
static_assert(language_names[VIME_ROMAJI] == "romaji");
static_assert(language_names[latin] == "latin");

std::string encode(std::u32string_view text);
bool decode(std::string_view bytes, std::u32string &out);
bool is_key(uint32_t language, char32_t key);
inline bool tone_key(char key) {
    return (key >= '1' && key <= '6') || key == 'v' || key == 'x' || key == 'q';
}
// Consume a digit or one of the single/doubled tone letters.
char take_tone(std::string_view &keys);
bool separator(uint32_t language, char32_t key);
uint32_t checksum(std::span<const uint8_t> data);

struct Suggestion {
    std::string text, reading;
    uint32_t cost, flags;
};

struct Word {
    uint32_t language;
    std::string_view key;
    std::string_view reading;
    std::string_view text;
    uint32_t cost;
    uint64_t breaks;

    // Japanese words store two grammar class IDs instead of a boundary mask.
    bool inflected() const { return language == VIME_JA || language == ja_next; }
    uint32_t left() const { return inflected() ? uint32_t(breaks) : 0; }
    uint32_t right() const { return inflected() ? uint32_t(breaks >> 32) : 0; }
};

struct Entry {
    uint32_t language;
    std::string key;
    std::string reading;
    std::string text;
    uint32_t cost;
    uint64_t breaks;

    auto operator<=>(const Entry &) const = default;
    bool prepare(std::string_view spelling);
};

// All views point into a validated immutable image. No pointer, native-size
// integer or compiler-dependent struct layout is stored on disk.
struct Shuangpin;
struct Bopomofo;
class Dictionary {
    std::shared_ptr<const Shuangpin> scheme;
    std::shared_ptr<const Bopomofo> bpmf;
    std::shared_ptr<const uint8_t> storage;
    std::string default_scheme;
    uint32_t version = 0;
    uint32_t count = 0;
    uint32_t block_count = 0;
    uint32_t rev_count = 0;
    uint32_t pool_bytes = 0;
    uint32_t bpmf_bytes = 0;
    const uint8_t *offsets = nullptr;
    const uint8_t *reverse = nullptr;
    const uint8_t *pool = nullptr;
    const uint8_t *bpmf_data = nullptr;
    const uint8_t *records = nullptr;
    const uint8_t *connections = nullptr;
    uint32_t classes = 0;
    size_t record_bytes = 0;
    bool cached = false;
    uint32_t lang_start[language_count + 1]{};
    uint32_t lang_block_start[language_count + 1]{};
    uint32_t rev_lang_start[language_count + 1]{};

    static bool valid_record(const Word &word, std::u32string &decoded);
    bool header(std::span<const uint8_t> bytes);
    bool matrix(size_t end);
    bool init_derived();
    static uint32_t read16(const uint8_t *p) {
        return uint32_t(p[0]) | (uint32_t(p[1]) << 8);
    }
    static uint32_t read24(const uint8_t *p) {
        return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16);
    }
    static uint32_t read32(const uint8_t *p) {
        return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
    }
    bool decode_v4(uint32_t language, size_t &pos, std::string_view prev_key,
                   uint64_t prev_breaks, bool is_head, Word &out,
                   std::string_view min_key = {}) const {
        if (pos >= record_bytes) return false;
        const uint8_t flags = records[pos++];
        const uint8_t k_mode = flags & 3u;
        const uint8_t r_mode = (flags >> 2) & 3u;
        const uint8_t t_mode = (flags >> 4) & 3u;
        const uint8_t b_mode = (flags >> 6) & 3u;
        if (k_mode == 3u) return false;
        if (is_head && k_mode == 2u) return false;

        auto read_str = [&](uint8_t mode, std::string_view fallback, std::string_view &dst) -> bool {
            if (mode == 2u) {
                dst = fallback;
                return true;
            }
            if (mode == 1u) {
                if (record_bytes - pos < 3) return false;
                const uint32_t off = read24(records + pos);
                pos += 3;
                if (off >= pool_bytes) return false;
                const uint8_t len = pool[off];
                if (!len || size_t(off) + 1 + len > pool_bytes) return false;
                dst = {reinterpret_cast<const char *>(pool + off + 1), len};
                return true;
            }
            if (pos >= record_bytes) return false;
            const uint8_t len = records[pos++];
            if (!len || record_bytes - pos < len) return false;
            dst = {reinterpret_cast<const char *>(records + pos), len};
            pos += len;
            return true;
        };

        // Compact alias record referencing a VIME_ZH entry (used by nineKey & initials).
        if (r_mode == 3u) {
            if (language == VIME_ZH || language == VIME_JA || language == ja_next ||
                t_mode > 1u || b_mode != 0u || record_bytes - pos < 3) return false;
            const uint32_t zh_local = read24(records + pos);
            pos += 3;
            const uint32_t zh_count = lang_start[VIME_ZH + 1] - lang_start[VIME_ZH];
            if (zh_local >= zh_count) return false;
            std::string_view key;
            if (!read_str(k_mode, prev_key, key)) return false;
            if (!min_key.empty() && key < min_key) {
                out = {language, key, {}, {}, 0, 0};
                return true;
            }
            const Word base = at_v4(lang_start[VIME_ZH] + zh_local);
            if (base.language != VIME_ZH) return false;
            const uint64_t breaks = t_mode == 0u ? base.breaks
                : (key.size() >= 2 && key.size() <= 63 ? ((uint64_t{1} << key.size()) - 2) : 0);
            out = {language, key, base.reading, base.text, base.cost, breaks};
            return true;
        }

        if (t_mode == 3u) return false;
        if (record_bytes - pos < 2) return false;
        uint32_t cost = read16(records + pos);
        pos += 2;
        if (cost == 0xFFFFu) {
            if (record_bytes - pos < 4) return false;
            cost = read32(records + pos);
            pos += 4;
            if (cost < 0xFFFFu) return false;
        }

        const bool inflected = (language == VIME_JA || language == ja_next);
        uint64_t breaks = 0;
        if (inflected) {
            if (b_mode == 0u) {
                if (is_head) return false;
                breaks = prev_breaks;
            } else if (b_mode == 1u) {
                if (record_bytes - pos < 3) return false;
                const uint32_t packed = read24(records + pos);
                pos += 3;
                breaks = uint64_t(packed & 0xFFFu) | (uint64_t(packed >> 12) << 32);
            } else {
                return false;
            }
        } else {
            if (b_mode == 1u) {
                if (record_bytes - pos < 2) return false;
                breaks = read16(records + pos);
                pos += 2;
                if (!breaks) return false;
            } else if (b_mode == 2u) {
                if (record_bytes - pos < 4) return false;
                breaks = read32(records + pos);
                pos += 4;
                if (breaks <= 0xFFFFu) return false;
            } else if (b_mode == 3u) {
                if (record_bytes - pos < 8) return false;
                breaks = read32(records + pos) | (uint64_t(read32(records + pos + 4)) << 32);
                pos += 8;
                if (breaks <= 0xFFFFFFFFu) return false;
            }
        }

        std::string_view key, reading, text;
        if (!read_str(k_mode, prev_key, key) ||
            !read_str(r_mode, key, reading) ||
            !read_str(t_mode, reading, text)) return false;
        out = {language, key, reading, text, cost, breaks};
        return true;
    }
    bool decode_v4_head_key(uint32_t language, size_t pos, std::string_view &out_key) const {
        if (pos >= record_bytes) return false;
        const uint8_t flags = records[pos++];
        const uint8_t k_mode = flags & 3u;
        const uint8_t r_mode = (flags >> 2) & 3u;
        const uint8_t b_mode = (flags >> 6) & 3u;
        if (k_mode >= 2u) return false;
        if (r_mode == 3u) {
            if (record_bytes - pos < 3) return false;
            pos += 3u;
        } else {
            if (record_bytes - pos < 2) return false;
            const uint32_t cost = read16(records + pos);
            pos += (cost == 0xFFFFu) ? 6u : 2u;
            if (language == VIME_JA || language == ja_next) {
                if (b_mode != 1u) return false;
                pos += 3u;
            } else {
                static constexpr uint8_t b_bytes[4] = {0, 2, 4, 8};
                pos += b_bytes[b_mode];
            }
        }
        if (k_mode == 1u) {
            if (pos > record_bytes || record_bytes - pos < 3) return false;
            const uint32_t off = read24(records + pos);
            if (off >= pool_bytes) return false;
            const uint8_t len = pool[off];
            if (!len || size_t(off) + 1 + len > pool_bytes) return false;
            out_key = {reinterpret_cast<const char *>(pool + off + 1), len};
            return true;
        }
        if (pos >= record_bytes) return false;
        const uint8_t len = records[pos++];
        if (!len || record_bytes - pos < len) return false;
        out_key = {reinterpret_cast<const char *>(records + pos), len};
        return true;
    }
    Word at_v4(uint32_t id) const;
    Word at(uint32_t i, bool surface) const;
    bool validate(std::span<const uint8_t> bytes);
public:
    bool select_scheme(std::string_view name);
    bool uses_scheme() const { return bool(scheme); }
    std::string_view scheme_initial(char key) const;
    std::string_view scheme_syllable(std::string_view pair) const;
    bool scheme_valid_pairs(std::string_view keys) const;
    bool uses_bopomofo() const { return bool(bpmf); }
    bool has_surface(uint32_t language) const {
        if (language >= language_count) return false;
        return version == format_version ? rev_lang_start[language] < rev_lang_start[language + 1] : true;
    }
    std::string encode_reading(std::string_view reading) const;
    std::string encode_bopomofo(std::string_view reading) const;
    using Visitor = std::function<bool(const Word &)>;
    void lookup_mandarin(std::string_view keys, const Visitor &visit) const;
    void lookup_nine_key(std::string_view keys, const Visitor &visit, bool allow_initials = false) const;
    void lookup_pairs(std::string_view keys, const Visitor &visit, bool allow_initials = false) const;
    void lookup_bopomofo(std::string_view keys, const Visitor &visit, bool allow_initials = false) const;
    void lookup_jyutping(std::string_view keys, const Visitor &visit) const;
    template<class F>
    void lookup_keys(uint32_t language, std::string_view keys, F visit, bool allow_initials = false) const {
        if (language == VIME_ZH) lookup_mandarin(keys, visit);
        else if (language == VIME_NINE_KEY) lookup_nine_key(keys, visit, allow_initials);
        else if (language == VIME_SHUANGPIN && scheme) lookup_pairs(keys, visit, allow_initials);
        else if (language == VIME_BOPOMOFO && bpmf) lookup_bopomofo(keys, visit, allow_initials);
        else if (language == VIME_JYUTPING && keys.find_first_of("vxq123456") != keys.npos)
            lookup_jyutping(keys, visit);
        else lookup(language, keys, false, false, visit);
    }
    bool load(std::span<const uint8_t> data);
    bool map_file(const char *file, const char *cache_directory = nullptr);
    uint32_t transition(uint32_t right, uint32_t left) const {
        if (right >= classes || left >= classes) return 0;
        const auto *cell = connections + 2 * (right * classes + left);
        return uint32_t(cell[0]) | (uint32_t(cell[1]) << 8);
    }
    template<class F>
    void lookup(uint32_t language, std::string_view query, bool surface, bool prefix, F visit) const {
        if (language >= language_count) return;
        if (version == format_version) {
            if (surface) {
                uint32_t lo = rev_lang_start[language], hi = rev_lang_start[language + 1];
                const uint32_t end = hi;
                auto rev_id = [&](uint32_t idx) {
                    const uint8_t *p = reverse + size_t(idx) * 3;
                    return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16);
                };
                while (lo < hi) {
                    const uint32_t mid = lo + (hi - lo) / 2;
                    const Word word = at_v4(rev_id(mid));
                    if (word.text < query) lo = mid + 1;
                    else hi = mid;
                }
                std::u32string decoded;
                for (; lo < end; ++lo) {
                    const Word word = at_v4(rev_id(lo));
                    if (word.language != language ||
                        !(prefix ? word.text.starts_with(query) : word.text == query)) break;
                    if (cached && !valid_record(word, decoded)) break;
                    if (!visit(word)) break;
                }
                return;
            }
            const uint32_t b_start = lang_block_start[language];
            const uint32_t b_end = lang_block_start[language + 1];
            if (b_start == b_end) return;
            auto block_offset = [&](uint32_t b) {
                const uint8_t *p = offsets + size_t(b) * 4;
                return size_t(uint32_t(p[0]) | (uint32_t(p[1]) << 8) |
                              (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24));
            };
            uint32_t lo = b_start, hi = b_end;
            while (lo < hi) {
                const uint32_t mid = lo + (hi - lo) / 2;
                std::string_view head_key;
                if (!decode_v4_head_key(language, block_offset(mid), head_key) || head_key < query) lo = mid + 1;
                else hi = mid;
            }
            if (lo > b_start) --lo;
            const uint32_t lang_end = lang_start[language + 1];
            std::u32string decoded;
            for (uint32_t b = lo; b < b_end; ++b) {
                size_t pos = block_offset(b);
                const uint32_t first_idx = lang_start[language] + (b - b_start) * v4_block_size;
                const uint32_t items = std::min(v4_block_size, lang_end - first_idx);
                std::string_view prev_key;
                uint64_t prev_breaks = 0;
                for (uint32_t j = 0; j < items; ++j) {
                    Word word{};
                    if (!decode_v4(language, pos, prev_key, prev_breaks, j == 0, word, query)) return;
                    prev_key = word.key;
                    prev_breaks = word.breaks;
                    if (word.key < query) continue;
                    if (!(prefix ? word.key.starts_with(query) : word.key == query)) return;
                    if (cached && !valid_record(word, decoded)) return;
                    if (!visit(word)) return;
                }
            }
            return;
        }
        auto value = [surface](const Word &word) { return surface ? word.text : word.key; };
        uint32_t lo = 0, hi = count;
        while (lo < hi) {
            const uint32_t mid = lo + (hi - lo) / 2;
            const Word word = at(mid, surface);
            if (word.language < language || (word.language == language && value(word) < query)) lo = mid + 1;
            else hi = mid;
        }
        for (; lo < count; ++lo) {
            const Word word = at(lo, surface);
            if (word.language != language || !(prefix ? value(word).starts_with(query) : value(word) == query))
                break;
            if (cached) {
                std::u32string decoded;
                if (!valid_record(word, decoded)) break;
            }
            if (!visit(word)) break;
        }
    }
};
} // namespace vime
