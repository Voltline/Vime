#include "dictionary.hpp"
#include <cstring>
#include <cstdio>
#include <map>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

namespace vime {

char take_tone(std::string_view &keys) {
    if (keys.empty() || !tone_key(keys.front())) return 0;
    const char first = keys.front();
    keys.remove_prefix(1);
    if (first >= '1' && first <= '6') return first;
    char tone = first == 'v' ? '1' : first == 'x' ? '2' : '3';
    if (!keys.empty() && keys.front() == first) {
        tone += 3;
        keys.remove_prefix(1);
    }
    return tone;
}

void Dictionary::lookup_jyutping(std::string_view keys, const Visitor &visit) const {
    if (keys.empty() || keys.size() > max_reading || tone_key(keys.front())) return;
    // The index is toneless. Compare explicit tones with the syllables in
    // the reading and project each matched boundary back onto input keys.
    char plain[max_reading];
    size_t length = 0;
    for (char c : keys) if (!tone_key(c)) plain[length++] = c;
    lookup(VIME_JYUTPING, {plain, length}, false, false, [&](Word word) {
        auto rest = keys;
        auto reading = word.reading;
        word.breaks = 0;
        while (!reading.empty()) {
            auto end = reading.find(' ');
            auto part = reading.substr(0, end);
            if (part.size() < 2 || part.back() < '1' || part.back() > '6') return true;
            const auto syllable = part.substr(0, part.size() - 1);
            if (!rest.starts_with(syllable)) return true;
            rest.remove_prefix(syllable.size());
            if (auto tone = take_tone(rest); tone && tone != part.back()) return true;
            if (end == reading.npos) break;
            if (rest.empty()) return true;
            word.breaks |= uint64_t{1} << rest.size();
            reading.remove_prefix(end + 1);
        }
        if (!rest.empty()) return true;
        word.key = keys;
        return visit(word);
    });
}

// Both directions borrow strings from the mapped pack. Each session selects
// its own mapping, leaving other sessions on the same dictionary unchanged.
struct Shuangpin {
    std::map<std::string_view, std::vector<std::string_view>> syllables;
    std::map<std::string_view, std::string_view> keys;
};

struct Bopomofo {
    std::map<std::string_view, std::string_view> to_pinyin;
    std::map<std::string_view, std::string_view> to_bopomofo;
};

bool Dictionary::select_scheme(std::string_view name) {
    if (name.empty()) {
        if (default_scheme.empty()) {
            scheme.reset();
            return true;
        }
        name = default_scheme;
    }
    auto index = std::make_shared<Shuangpin>();
    bool valid = true;
    lookup(sp_code, name, false, false, [&](const Word &word) {
        if (word.text.size() != 2 || word.text.find_first_not_of("abcdefghijklmnopqrstuvwxyz;") != word.text.npos ||
            word.reading.size() > 8 || word.reading.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != word.reading.npos ||
            !index->keys.emplace(word.reading, word.text).second || index->keys.size() > 1024) {
            valid = false;
            return false;
        }
        index->syllables[word.text].push_back(word.reading);
        return true;
    });
    if (!valid || index->keys.empty()) return false;
    scheme = std::move(index);
    return true;
}

std::string Dictionary::encode_reading(std::string_view reading) const {
    std::string result;
    while (!reading.empty()) {
        auto split = reading.find(' ');
        auto it = scheme->keys.find(reading.substr(0, split));
        if (it == scheme->keys.end()) return {};
        result += it->second;
        if (split == reading.npos) break;
        reading.remove_prefix(split + 1);
    }
    return result;
}

std::string Dictionary::encode_bopomofo(std::string_view reading) const {
    if (!bpmf) return {};
    std::string result;
    while (!reading.empty()) {
        auto split = reading.find(' ');
        auto it = bpmf->to_bopomofo.find(reading.substr(0, split));
        if (it == bpmf->to_bopomofo.end()) return {};
        result += it->second;
        if (split == reading.npos) break;
        reading.remove_prefix(split + 1);
    }
    return result;
}

void Dictionary::lookup_bopomofo(std::string_view keys, const Visitor &visit) const {
    if (!bpmf || keys.empty() || keys.size() % 3) return;
    const size_t symbols = keys.size() / 3;
    if (symbols > max_reading) return;
    std::string query, reading;
    std::vector<Word> words;
    auto expand = [&](auto &self, size_t sym_at, uint64_t breaks) -> void {
        const size_t max_len = std::min<size_t>(3, symbols - sym_at);
        const size_t q_len = query.size(), r_len = reading.size();
        for (size_t len = 1; len <= max_len; ++len) {
            auto part = keys.substr(sym_at * 3, len * 3);
            auto it = bpmf->to_pinyin.find(part);
            if (it == bpmf->to_pinyin.end()) continue;
            query += it->second;
            if (sym_at) reading += ' ';
            reading += it->second;
            const size_t next_at = sym_at + len;
            uint64_t next_breaks = breaks;
            if (next_at < symbols) next_breaks |= uint64_t{1} << (symbols - next_at);
            if (next_at == symbols) {
                lookup(VIME_ZH, query, false, false, [&](Word w) {
                    if (w.reading != reading) return true;
                    w.language = VIME_BOPOMOFO;
                    w.key = keys;
                    w.breaks = next_breaks;
                    words.push_back(w);
                    return true;
                });
            } else {
                bool found = false;
                lookup(VIME_ZH, query, false, true, [&](const Word &) { found = true; return false; });
                if (found) self(self, next_at, next_breaks);
            }
            query.resize(q_len);
            reading.resize(r_len);
        }
    };
    expand(expand, 0, 0);
    std::sort(words.begin(), words.end(), [](const Word &a, const Word &b) {
        return std::tie(a.cost, a.reading, a.text) < std::tie(b.cost, b.reading, b.text);
    });
    for (auto &word : words) if (!visit(word)) break;
}

void Dictionary::lookup_pairs(std::string_view keys, const Visitor &visit) const {
    if (keys.empty() || keys.size() % 2 || keys.size() > max_reading) return;
    // A pair may have several readings. Discard branches as soon as they
    // cease to be a Mandarin prefix and merge homophones in dictionary order.
    if (keys.size() == 2) {
        auto it = scheme->syllables.find(keys);
        if (it == scheme->syllables.end()) return;
        if (it->second.size() == 1) {
            const auto syllable = it->second.front();
            lookup(VIME_ZH, syllable, false, false, [&](Word w) {
                if (w.reading != syllable) return true;
                return visit({VIME_SHUANGPIN, keys, w.reading, w.text, w.cost, 0});
            });
            return;
        }
    }
    uint64_t boundaries = 0;
    for (size_t bit = 2; bit < keys.size(); bit += 2) boundaries |= uint64_t{1} << bit;
    std::string query, reading;
    std::vector<Word> words;
    auto expand = [&](auto &self, size_t at) -> void {
        auto it = scheme->syllables.find(keys.substr(at, 2));
        if (it == scheme->syllables.end()) return;
        const size_t length = query.size(), spaced = reading.size();
        for (auto part : it->second) {
            query += part;
            if (at) reading += ' ';
            reading += part;
            if (at + 2 == keys.size()) {
                lookup(VIME_ZH, query, false, false, [&](Word w) {
                    if (w.reading != reading) return true;
                    w.language = VIME_SHUANGPIN;
                    w.key = keys;
                    w.breaks = boundaries;
                    words.push_back(w);
                    return true;
                });
            } else {
                bool found = false;
                lookup(VIME_ZH, query, false, true, [&](const Word &) { found = true; return false; });
                if (found) self(self, at + 2);
            }
            query.resize(length);
            reading.resize(spaced);
        }
    };
    expand(expand, 0);
    std::sort(words.begin(), words.end(), [](const Word &a, const Word &b) {
        return std::tie(a.cost, a.reading, a.text) < std::tie(b.cost, b.reading, b.text);
    });
    for (auto &word : words) if (!visit(word)) break;
}

std::string encode(std::u32string_view text) {
    std::string bytes;
    for (auto c : text) {
        if (c < 128) {
            bytes += char(c);
            continue;
        }
        int extra = c < 0x800 ? 1 : c < 0x10000 ? 2 : 3;
        bytes += char((extra == 1 ? 0xc0 : extra == 2 ? 0xe0 : 0xf0) | (c >> (extra * 6)));
        while (extra--) bytes += char(0x80 | ((c >> (extra * 6)) & 0x3f));
    }
    return bytes;
}

bool decode(std::string_view bytes, std::u32string &out) {
    out.clear();
    for (size_t i = 0; i < bytes.size();) {
        const auto lead = static_cast<uint8_t>(bytes[i++]);
        if (lead < 0x80) {
            if (lead < 0x20 || lead == 0x7f) return false;
            out.push_back(lead);
            continue;
        }
        if (lead < 0xc2 || lead > 0xf4) return false;
        const unsigned extra = lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 3;
        char32_t scalar = lead & (0x3f >> extra);
        if (bytes.size() - i < extra) return false;
        for (unsigned j = 0; j < extra; ++j) {
            const auto byte = static_cast<uint8_t>(bytes[i++]);
            if ((byte & 0xc0) != 0x80) return false;
            scalar = (scalar << 6) | (byte & 0x3f);
        }
        if ((extra == 2 && scalar < 0x800) || (extra == 3 && scalar < 0x10000) ||
            (scalar >= 0xd800 && scalar <= 0xdfff) || scalar > 0x10ffff) return false;
        out.push_back(scalar);
    }
    return true;
}

uint32_t checksum(std::span<const uint8_t> data) {
    uint32_t hash = 2166136261u;
    for (const auto byte : data) hash = (hash ^ byte) * 16777619u;
    return hash;
}

bool is_key(uint32_t language, char32_t key) {
    switch (language) {
    case emoji: case ja_next: case s2t: case t2s: case tw: case twvar: case hk: return key > ' ';
    case sp_code: case jpinyin: case initials: case latin: return key >= 'a' && key <= 'z';
    case VIME_KOREAN: case ko_noun: return key >= U'ㄱ' && key <= U'ㅣ';
    case VIME_NINE_KEY: return key >= '2' && key <= '9';
    case VIME_BOPOMOFO: return key >= 0x3105 && key <= 0x3129;
    case VIME_JA: return (key >= 0x3041 && key <= 0x3096) ||
                         (key >= 0x30a1 && key <= 0x30fa) || key == 0x30fc;
    case VIME_SHUANGPIN: return (key >= 'a' && key <= 'z') || key == ';';
    case VIME_JYUTPING: return (key >= 'a' && key <= 'z') || (key >= '1' && key <= '6');
    case VIME_ZH: case VIME_CANGJIE: case VIME_QUICK: case VIME_WUBI:
        return key >= 'a' && key <= 'z';
    default: return false;
    }
}

bool separator(uint32_t language, char32_t key) {
    if (language == VIME_BOPOMOFO)
        return key == U'ˊ' || key == U'ˇ' || key == U'ˋ' || key == U'˙';
    return key == U'\'' && (language == VIME_ZH || language == VIME_NINE_KEY ||
                            language == VIME_JYUTPING || language == VIME_SHUANGPIN);
}

static bool valid_label(std::string_view value) {
    if (value.empty() || value.size() > 255 || value.front() == ' ' || value.back() == ' ' ||
        value.find("  ") != value.npos) return false;
    std::u32string decoded;
    return decode(value, decoded);
}

bool Entry::prepare(std::string_view spelling) {
    if (!valid_label(text) || !valid_label(reading) || cost > 1'000'000 ||
        !valid_label(spelling)) return false;
    std::u32string decoded;
    if (!decode(spelling, decoded) || decoded.size() > max_reading || !language) return false;
    breaks = 0;
    size_t length = 0;
    for (auto it = decoded.rbegin(); it != decoded.rend(); ++it) {
        if (*it == ' ') breaks |= uint64_t{1} << length;
        else if (is_key(language, *it)) ++length;
        else return false;
    }
    key.clear();
    for (char c : spelling) if (c != ' ') key += c;
    return !key.empty();
}

Word Dictionary::at_v4(uint32_t id) const {
    if (id >= count) return {};
    uint32_t lo = 1, hi = language_count;
    while (lo < hi) {
        const uint32_t mid = lo + (hi - lo) / 2;
        if (lang_start[mid + 1] <= id) lo = mid + 1;
        else hi = mid;
    }
    const uint32_t lang = lo;
    const uint32_t local = id - lang_start[lang];
    const uint32_t block = lang_block_start[lang] + local / v4_block_size;
    const uint32_t step = local % v4_block_size;
    size_t pos = read32(offsets + size_t(block) * 4);
    Word word{};
    std::string_view prev_key;
    uint64_t prev_breaks = 0;
    for (uint32_t j = 0; j <= step; ++j) {
        if (!decode_v4(lang, pos, prev_key, prev_breaks, j == 0, word)) return {};
        prev_key = word.key;
        prev_breaks = word.breaks;
    }
    return word;
}

Word Dictionary::at(uint32_t i, bool surface) const {
    if (surface) i = read32(reverse + 4 * i);
    if (i >= count) return {};
    const size_t offset = read32(offsets + 4 * i);
    if (record_bytes < 16 || offset > record_bytes - 16) return {};
    const auto *p = records + offset;
    if (offset + 16 + p[1] + p[2] + p[3] > record_bytes) return {};
    const auto *key = reinterpret_cast<const char *>(p + 16);
    return {p[0], {key, p[1]}, {key + p[1], p[2]}, {key + p[1] + p[2], p[3]},
            read32(p + 4), read32(p + 8) | (uint64_t(read32(p + 12)) << 32)};
}

bool Dictionary::header(std::span<const uint8_t> bytes) {
    if (bytes.size() < 16 || bytes.size() > max_bytes || std::memcmp(bytes.data(), "VDIC", 4))
        return false;
    version = read32(bytes.data() + 4);
    count = read32(bytes.data() + 8);
    if (!count || count > max_words) return false;
    classes = 0;
    connections = nullptr;
    pool = nullptr;
    pool_bytes = 0;
    bpmf_data = nullptr;
    bpmf_bytes = 0;
    bpmf.reset();
    scheme.reset();
    default_scheme.clear();
    block_count = 0;
    rev_count = 0;
    cached = false;

    if (version == legacy_format_version) {
        if (bytes.size() < 16 + size_t(count) * 8) return false;
        offsets = bytes.data() + 16;
        reverse = offsets + size_t(count) * 4;
        records = reverse + size_t(count) * 4;
        record_bytes = bytes.size() - (16 + size_t(count) * 8);
        return record_bytes >= size_t(count) * 16;
    }
    if (version != format_version) return false;

    constexpr size_t table_entries = language_count + 1;
    constexpr size_t fixed_header = 52 + 3 * table_entries * 4;
    if (bytes.size() < fixed_header) return false;
    block_count = read32(bytes.data() + 16);
    rev_count = read32(bytes.data() + 20);
    pool_bytes = read32(bytes.data() + 24);
    const uint32_t rec_sz = read32(bytes.data() + 28);
    const char *scheme_raw = reinterpret_cast<const char *>(bytes.data() + 32);
    size_t scheme_len = 0;
    while (scheme_len < 16 && scheme_raw[scheme_len] != '\0') ++scheme_len;
    if (scheme_len == 16) return false;
    for (size_t i = scheme_len; i < 16; ++i) if (scheme_raw[i] != '\0') return false;
    default_scheme.assign(scheme_raw, scheme_len);
    bpmf_bytes = read32(bytes.data() + 48);
    if (!block_count || rev_count > count || pool_bytes > v4_pool_limit || bpmf_bytes > 65536 || !rec_sz)
        return false;

    const uint8_t *t = bytes.data() + 52;
    for (size_t i = 0; i < table_entries; ++i) lang_start[i] = read32(t + i * 4);
    t += table_entries * 4;
    for (size_t i = 0; i < table_entries; ++i) lang_block_start[i] = read32(t + i * 4);
    t += table_entries * 4;
    for (size_t i = 0; i < table_entries; ++i) rev_lang_start[i] = read32(t + i * 4);

    if (lang_start[0] || lang_start[1] || lang_start[language_count] != count ||
        lang_block_start[0] || lang_block_start[1] || lang_block_start[language_count] != block_count ||
        rev_lang_start[0] || rev_lang_start[1] || rev_lang_start[language_count] != rev_count)
        return false;
    for (uint32_t l = 1; l < language_count; ++l) {
        if (lang_start[l] > lang_start[l + 1] || rev_lang_start[l] > rev_lang_start[l + 1]) return false;
        const uint32_t n = lang_start[l + 1] - lang_start[l];
        const uint32_t expected_blocks = (n + v4_block_size - 1) / v4_block_size;
        if (lang_block_start[l + 1] < lang_block_start[l] ||
            lang_block_start[l + 1] - lang_block_start[l] != expected_blocks) return false;
        if (rev_lang_start[l + 1] - rev_lang_start[l] > n) return false;
    }

    const size_t off_bytes = size_t(block_count) * 4;
    const size_t rev_bytes = size_t(rev_count) * 3;
    const size_t prefix = fixed_header + off_bytes + rev_bytes + size_t(pool_bytes) + size_t(bpmf_bytes);
    if (bytes.size() < prefix || bytes.size() - prefix < size_t(rec_sz)) return false;
    offsets = bytes.data() + fixed_header;
    reverse = offsets + off_bytes;
    pool = reverse + rev_bytes;
    bpmf_data = pool + pool_bytes;
    records = bpmf_data + bpmf_bytes;
    record_bytes = bytes.size() - prefix;
    return matrix(rec_sz);
}

bool Dictionary::init_derived() {
    if (bpmf_bytes) {
        auto index = std::make_shared<Bopomofo>();
        size_t p = 0;
        std::u32string decoded;
        while (p < bpmf_bytes) {
            const uint8_t bp_len = bpmf_data[p++];
            if (!bp_len || bp_len % 3 || bpmf_bytes - p <= bp_len) return false;
            std::string_view bp(reinterpret_cast<const char *>(bpmf_data + p), bp_len);
            p += bp_len;
            const uint8_t py_len = bpmf_data[p++];
            if (!py_len || py_len > 8 || bpmf_bytes - p < py_len) return false;
            std::string_view py(reinterpret_cast<const char *>(bpmf_data + p), py_len);
            p += py_len;
            if (!decode(bp, decoded) || decoded.size() > 3) return false;
            for (auto c : decoded) if (!is_key(VIME_BOPOMOFO, c)) return false;
            if (py.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != py.npos) return false;
            if (!index->to_pinyin.emplace(bp, py).second ||
                !index->to_bopomofo.emplace(py, bp).second || index->to_pinyin.size() > 1024)
                return false;
        }
        if (index->to_pinyin.empty()) return false;
        bpmf = std::move(index);
    }
    if (!default_scheme.empty() && !select_scheme(default_scheme)) return false;
    return true;
}

bool Dictionary::matrix(size_t end) {
    if (end > record_bytes) return false;
    if (end < record_bytes) {
        if (record_bytes - end < 4) return false;
        classes = read32(records + end);
        if (!classes || classes > max_classes || record_bytes - end != 4 + 2 * classes * classes) return false;
        connections = records + end + 4;
    }
    record_bytes = end;
    return true;
}

bool Dictionary::valid_record(const Word &word, std::u32string &decoded) {
    if (word.key.empty() || word.cost > 1'000'000 || !valid_label(word.reading) ||
        !valid_label(word.text) || !decode(word.key, decoded) || decoded.size() > max_reading) return false;
    if (!word.inflected() && ((word.breaks & 1) || (decoded.size() < 64 && word.breaks >> decoded.size())))
        return false;
    for (auto key : decoded) if (!is_key(word.language, key)) return false;
    return true;
}

bool Dictionary::validate(std::span<const uint8_t> bytes) {
    if (!header(bytes) || read32(bytes.data() + 12) != checksum(bytes.subspan(16))) return false;
    if (version == format_version) {
        size_t p = 0;
        while (p < pool_bytes) {
            const uint8_t len = pool[p++];
            if (!len || pool_bytes - p < len) return false;
            if (!valid_label({reinterpret_cast<const char *>(pool + p), len})) return false;
            p += len;
        }
        size_t next = 0;
        uint32_t max_class = 0;
        std::u32string decoded;
        for (uint32_t l = 1; l < language_count; ++l) {
            const uint32_t b_start = lang_block_start[l], b_end = lang_block_start[l + 1];
            const uint32_t l_end = lang_start[l + 1];
            Word previous{};
            for (uint32_t b = b_start; b < b_end; ++b) {
                if (read32(offsets + size_t(b) * 4) != next) return false;
                const uint32_t first_idx = lang_start[l] + (b - b_start) * v4_block_size;
                const uint32_t items = std::min(v4_block_size, l_end - first_idx);
                std::string_view prev_key;
                uint64_t prev_breaks = 0;
                for (uint32_t j = 0; j < items; ++j) {
                    Word word{};
                    if (!decode_v4(l, next, prev_key, prev_breaks, j == 0, word)) return false;
                    if (!valid_record(word, decoded)) return false;
                    if (word.inflected()) max_class = std::max({max_class, word.left(), word.right()});
                    if (previous.language == l &&
                        std::tie(previous.key, previous.cost) > std::tie(word.key, word.cost))
                        return false;
                    previous = word;
                    prev_key = word.key;
                    prev_breaks = word.breaks;
                }
            }
        }
        if (next != record_bytes) return false;
        if (max_class && max_class >= classes) return false;

        std::vector<bool> seen(count);
        for (uint32_t l = 1; l < language_count; ++l) {
            Word previous{};
            for (uint32_t i = rev_lang_start[l]; i < rev_lang_start[l + 1]; ++i) {
                const uint32_t id = read24(reverse + size_t(i) * 3);
                if (id < lang_start[l] || id >= lang_start[l + 1] || seen[id]) return false;
                seen[id] = true;
                const Word word = at_v4(id);
                if (word.language != l) return false;
                if (previous.language == l &&
                    std::tie(previous.text, previous.cost) > std::tie(word.text, word.cost))
                    return false;
                previous = word;
            }
        }
        return init_derived();
    }

    const size_t size = record_bytes;
    size_t next = 0;
    uint32_t max_class = 0;
    Word previous{};
    std::u32string decoded;
    for (uint32_t i = 0; i < count; ++i) {
        const auto offset = read32(offsets + 4 * i);
        if (offset != next || size - next < 16) return false;
        const auto *p = records + offset;
        next += 16 + p[1] + p[2] + p[3];
        if (next > size) return false;
        const auto word = at(i, false);
        if (!valid_record(word, decoded)) return false;
        if (word.inflected()) max_class = std::max({max_class, word.left(), word.right()});
        if (std::tie(previous.language, previous.key, previous.cost) >
            std::tie(word.language, word.key, word.cost)) return false;
        previous = word;
    }
    if (!matrix(next) || (max_class && max_class >= classes)) return false;
    // Verify permutation and order after all variable-length records are safe.
    std::vector<bool> seen(count);
    previous = {};
    for (uint32_t i = 0; i < count; ++i) {
        const auto id = read32(reverse + 4 * i);
        if (id >= count || seen[id]) return false;
        seen[id] = true;
        const auto word = at(id, false);
        if (std::tie(previous.language, previous.text, previous.cost) >
            std::tie(word.language, word.text, word.cost)) return false;
        previous = word;
    }
    return true;
}

bool Dictionary::load(std::span<const uint8_t> data) {
    if (data.empty() || data.size() > max_bytes) return false;
    auto bytes = std::shared_ptr<uint8_t>(new uint8_t[data.size()], std::default_delete<uint8_t[]>());
    std::memcpy(bytes.get(), data.data(), data.size());
    storage = bytes;
    return validate({storage.get(), data.size()});
}

namespace {
// A receipt only applies to the same immutable file in trusted local storage.
// Derive all offsets and dimensions from the mapped bytes, never the receipt.
std::string identity(const struct stat &s, uint32_t ver, uint32_t words, uint32_t hash) {
#ifdef __APPLE__
    auto modified = s.st_mtimespec, changed = s.st_ctimespec;
#else
    auto modified = s.st_mtim, changed = s.st_ctim;
#endif
    return "VimeValidation1 " + std::to_string(ver) + " " + std::to_string(s.st_dev) +
        " " + std::to_string(s.st_ino) + " " + std::to_string(s.st_size) +
        " " + std::to_string(modified.tv_sec) + " " + std::to_string(modified.tv_nsec) +
        " " + std::to_string(changed.tv_sec) + " " + std::to_string(changed.tv_nsec) +
        " " + std::to_string(words) + " " + std::to_string(hash) + "\n";
}

bool matches(const std::string &path, std::string_view expected) {
    int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return false;
    char buffer[256];
    struct stat info{};
    const bool valid = !fstat(fd, &info) && S_ISREG(info.st_mode) && info.st_size == off_t(expected.size())
        && expected.size() < sizeof(buffer) && read(fd, buffer, sizeof(buffer)) == ssize_t(expected.size())
        && std::string_view(buffer, expected.size()) == expected;
    close(fd);
    return valid;
}

void persist(const std::string &path, std::string_view receipt, const struct stat &source) {
    struct stat existing{};
    if (!lstat(path.c_str(), &existing) && (!S_ISREG(existing.st_mode) ||
        (existing.st_dev == source.st_dev && existing.st_ino == source.st_ino))) return;
    auto temporary = path + ".XXXXXX";
    int fd = mkstemp(temporary.data());
    if (fd < 0) return;
    bool wrote = write(fd, receipt.data(), receipt.size()) == ssize_t(receipt.size());
    if (close(fd) || !wrote || rename(temporary.c_str(), path.c_str())) unlink(temporary.c_str());
}
} // namespace

bool Dictionary::map_file(const char *file, const char *cache_directory) {
    int fd = open(file, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    struct stat info{};
    const bool valid = !fstat(fd, &info) && S_ISREG(info.st_mode) &&
                       info.st_size > 0 && uint64_t(info.st_size) <= max_bytes;
    size_t size = valid ? size_t(info.st_size) : 0;
    void *mapping = valid ? mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0) : MAP_FAILED;
    close(fd);
    if (mapping == MAP_FAILED) return false;
    storage = std::shared_ptr<const uint8_t>(static_cast<uint8_t *>(mapping),
        [size](const uint8_t *p) { munmap(const_cast<uint8_t *>(p), size); });
    std::span<const uint8_t> bytes(storage.get(), size);
    if (!cache_directory || !*cache_directory) return validate(bytes);
    if (!header(bytes)) return false;
    std::string path = std::string(cache_directory) + "/vime-native.validation";
    auto stamp = identity(info, version, count, read32(bytes.data() + 12));
    if (matches(path, stamp)) {
        if (version == legacy_format_version) {
            const size_t last = read32(offsets + (count - 1) * 4);
            if (last > record_bytes - 16) return false;
            const auto *p = records + last;
            if (!matrix(last + 16 + p[1] + p[2] + p[3])) return false;
        }
        cached = true;
        return init_derived();
    }
    if (!validate(bytes)) return false;
    persist(path, stamp, info);
    return true;
}
} // namespace vime
