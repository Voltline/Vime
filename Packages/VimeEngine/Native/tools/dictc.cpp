#include "dictionary.hpp"
#include <algorithm>
#include <array>
#include <charconv>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <numeric>
#include <unordered_map>

using namespace vime;

namespace {
struct ZhLookupKey {
    std::string_view reading;
    std::string_view text;
    uint32_t cost;
    bool operator==(const ZhLookupKey &) const = default;
};

struct ZhLookupHash {
    size_t operator()(const ZhLookupKey &k) const noexcept {
        size_t h = std::hash<std::string_view>{}(k.reading);
        h ^= std::hash<std::string_view>{}(k.text) + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
        h ^= std::hash<uint32_t>{}(k.cost) + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
        return h;
    }
};

struct SimpleRow {
    std::string key;
    std::string_view reading;
    std::string_view text;
    uint32_t cost;
    uint64_t breaks;
    auto operator<=>(const SimpleRow &) const = default;
};

// Try to elide static VIME_SHUANGPIN rows when a spCode scheme reproduces them identically.
std::string try_elide_shuangpin(std::vector<Entry> &rows) {
    std::vector<const Entry *> zh_rows, sp_rows;
    std::map<std::string_view, std::unordered_map<std::string_view, std::string_view>> schemes;
    for (const auto &e : rows) {
        if (e.language == VIME_ZH) zh_rows.push_back(&e);
        else if (e.language == VIME_SHUANGPIN) sp_rows.push_back(&e);
        else if (e.language == sp_code && e.key.size() <= 15 && e.text.size() == 2 && e.cost == 0)
            schemes[e.key][e.reading] = e.text;
    }
    if (zh_rows.empty() || sp_rows.empty() || schemes.empty()) return {};

    std::vector<SimpleRow> actual;
    actual.reserve(sp_rows.size());
    for (const auto *e : sp_rows) actual.push_back({e->key, e->reading, e->text, e->cost, e->breaks});
    std::sort(actual.begin(), actual.end());

    for (const auto &[name, tbl] : schemes) {
        std::vector<SimpleRow> generated;
        generated.reserve(sp_rows.size());
        for (const auto *e : zh_rows) {
            std::string_view rem = e->reading;
            std::string encoded;
            bool ok = true;
            while (!rem.empty()) {
                auto sp = rem.find(' ');
                auto it = tbl.find(rem.substr(0, sp));
                if (it == tbl.end()) { ok = false; break; }
                encoded += it->second;
                if (sp == rem.npos) break;
                rem.remove_prefix(sp + 1);
            }
            if (!ok || encoded.size() > max_reading) continue;
            uint64_t breaks = 0;
            for (size_t bit = 2; bit < encoded.size(); bit += 2) breaks |= uint64_t{1} << bit;
            generated.push_back({std::move(encoded), e->reading, e->text, e->cost, breaks});
        }
        if (generated.size() != actual.size()) continue;
        std::sort(generated.begin(), generated.end());
        if (generated == actual) {
            std::string chosen(name);
            std::erase_if(rows, [](const Entry &e) { return e.language == VIME_SHUANGPIN; });
            return chosen;
        }
    }
    return {};
}

// Try to elide static VIME_BOPOMOFO rows when a 1-to-1 syllable bijection over VIME_ZH matches identically.
std::vector<uint8_t> try_elide_bopomofo(std::vector<Entry> &rows) {
    std::vector<const Entry *> zh_rows, bp_rows;
    for (const auto &e : rows) {
        if (e.language == VIME_ZH) zh_rows.push_back(&e);
        else if (e.language == VIME_BOPOMOFO) bp_rows.push_back(&e);
    }
    if (zh_rows.empty() || bp_rows.empty()) return {};

    std::map<std::string_view, std::string_view> bp_to_py, py_to_bp;
    for (const auto *e : bp_rows) {
        if (e->key.size() % 3) return {};
        const size_t syms = e->key.size() / 3;
        std::vector<std::string_view> bp_parts;
        size_t start = 0;
        for (size_t i = 0; i < syms; ++i) {
            const size_t right_len = syms - 1 - i;
            if (right_len > 0 && right_len < 64 && ((e->breaks >> right_len) & 1u)) {
                bp_parts.push_back(std::string_view(e->key).substr(start * 3, (i + 1 - start) * 3));
                start = i + 1;
            }
        }
        bp_parts.push_back(std::string_view(e->key).substr(start * 3));

        std::vector<std::string_view> py_parts;
        std::string_view rem = e->reading;
        while (!rem.empty()) {
            auto sp = rem.find(' ');
            py_parts.push_back(rem.substr(0, sp));
            if (sp == rem.npos) break;
            rem.remove_prefix(sp + 1);
        }
        if (bp_parts.size() != py_parts.size()) return {};
        for (size_t i = 0; i < bp_parts.size(); ++i) {
            auto bp = bp_parts[i], py = py_parts[i];
            if (bp.size() < 3 || bp.size() > 9 || py.empty() || py.size() > 8 ||
                py.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != py.npos) return {};
            auto it1 = bp_to_py.find(bp);
            if (it1 != bp_to_py.end() && it1->second != py) return {};
            auto it2 = py_to_bp.find(py);
            if (it2 != py_to_bp.end() && it2->second != bp) return {};
            bp_to_py[bp] = py;
            py_to_bp[py] = bp;
        }
    }
    if (bp_to_py.empty() || bp_to_py.size() > 1024) return {};

    std::vector<SimpleRow> actual, generated;
    actual.reserve(bp_rows.size());
    for (const auto *e : bp_rows) actual.push_back({e->key, e->reading, e->text, e->cost, e->breaks});
    std::sort(actual.begin(), actual.end());

    generated.reserve(bp_rows.size());
    for (const auto *e : zh_rows) {
        std::string_view rem = e->reading;
        std::string encoded;
        std::vector<size_t> sym_lens;
        bool ok = true;
        while (!rem.empty()) {
            auto sp = rem.find(' ');
            auto it = py_to_bp.find(rem.substr(0, sp));
            if (it == py_to_bp.end()) { ok = false; break; }
            encoded += it->second;
            sym_lens.push_back(it->second.size() / 3);
            if (sp == rem.npos) break;
            rem.remove_prefix(sp + 1);
        }
        if (!ok) continue;
        const size_t total_syms = encoded.size() / 3;
        if (total_syms > max_reading) continue;
        uint64_t breaks = 0;
        size_t pos = 0;
        for (size_t i = 0; i + 1 < sym_lens.size(); ++i) {
            pos += sym_lens[i];
            breaks |= uint64_t{1} << (total_syms - pos);
        }
        generated.push_back({std::move(encoded), e->reading, e->text, e->cost, breaks});
    }
    if (generated.size() != actual.size()) return {};
    std::sort(generated.begin(), generated.end());
    if (generated != actual) return {};

    std::vector<uint8_t> table;
    for (const auto &[bp, py] : bp_to_py) {
        table.push_back(uint8_t(bp.size()));
        table.insert(table.end(), bp.begin(), bp.end());
        table.push_back(uint8_t(py.size()));
        table.insert(table.end(), py.begin(), py.end());
    }
    if (table.size() > 65536) return {};
    std::erase_if(rows, [](const Entry &e) { return e.language == VIME_BOPOMOFO; });
    return table;
}
} // namespace

static bool parse(std::string_view line, Entry &entry) {
    std::array<std::string_view, 3> fields;
    for (auto &field : fields) {
        const auto end = line.find('\t');
        if (end == line.npos) return false;
        field = line.substr(0, end);
        line.remove_prefix(end + 1);
    }
    entry.language = 0;
    for (uint32_t i = 1; i < std::size(language_names); ++i)
        if (fields[0] == language_names[i]) entry.language = i;
    entry.reading = fields[1];
    entry.text = fields[2];
    const auto split = line.find('\t');
    const auto *end = line.data() + std::min(split, line.size());
    const auto result = std::from_chars(line.data(), end, entry.cost);
    if (result.ec != std::errc{} || result.ptr != end) return false;
    if (entry.language == VIME_JA || entry.language == ja_next) {
        if (entry.reading.find(' ') != line.npos || !entry.prepare(entry.language == ja_next ? "next" : fields[1])) return false;
        if (split == line.npos) return true;
        auto ids = line.substr(split + 1);
        const auto tab = ids.find('\t');
        if (tab == ids.npos) return false;
        uint32_t left, right;
        const auto mid = ids.data() + tab;
        auto l = std::from_chars(ids.data(), mid, left);
        auto r = std::from_chars(mid + 1, ids.data() + ids.size(), right);
        if (l.ec != std::errc{} || l.ptr != mid || r.ec != std::errc{} ||
            r.ptr != ids.data() + ids.size() || left >= max_classes || right >= max_classes) return false;
        entry.breaks = left | (uint64_t(right) << 32);
        return true;
    }
    // The optional typed spelling differs from the reading on non-alphabetic layouts.
    if (split != line.npos && entry.language <= VIME_JA) return false;
    return entry.prepare(split == line.npos ? fields[1] : line.substr(split + 1));
}

static void write16(std::vector<uint8_t> &out, uint32_t n) {
    out.push_back(uint8_t(n));
    out.push_back(uint8_t(n >> 8));
}

static void write24(std::vector<uint8_t> &out, uint32_t n) {
    out.push_back(uint8_t(n));
    out.push_back(uint8_t(n >> 8));
    out.push_back(uint8_t(n >> 16));
}

static void write32(std::vector<uint8_t> &out, uint32_t n) {
    for (unsigned shift = 0; shift < 32; shift += 8) out.push_back(uint8_t(n >> shift));
}

int main(int argc, char **argv) {
    if (argc != 3 && argc != 4) {
        std::cerr << "usage: vime-dictc input.tsv output.vdict [connection.txt]\n";
        return 2;
    }
    std::ifstream input(argv[1]);
    std::vector<Entry> rows;
    std::string line;
    size_t number = 0;
    while (std::getline(input, line)) {
        ++number;
        if (line.ends_with('\r')) line.pop_back();
        if (line.empty() || line[0] == '#') continue;
        if (rows.size() == size_t(max_words) * 2 || !parse(line, rows.emplace_back())) {
            std::cerr << "Invalid dictionary entry at line " << number << '\n';
            return 1;
        }
    }
    if (!input.eof() || input.bad() || rows.empty()) {
        std::cerr << "Empty or unreadable dictionary\n";
        return 1;
    }
    std::sort(rows.begin(), rows.end(), [](const Entry &a, const Entry &b) {
        return std::tie(a.language, a.key, a.reading, a.text, a.breaks, a.cost) <
               std::tie(b.language, b.key, b.reading, b.text, b.breaks, b.cost);
    });
    rows.erase(std::unique(rows.begin(), rows.end(), [](const Entry &a, const Entry &b) {
        return std::tie(a.language, a.key, a.reading, a.text, a.breaks) ==
               std::tie(b.language, b.key, b.reading, b.text, b.breaks);
    }), rows.end());
    std::sort(rows.begin(), rows.end(), [](const Entry &a, const Entry &b) {
        return std::tie(a.language, a.key, a.cost, a.reading, a.text, a.breaks) <
               std::tie(b.language, b.key, b.cost, b.reading, b.text, b.breaks);
    });

    const std::string default_scheme = try_elide_shuangpin(rows);
    const std::vector<uint8_t> bpmf_data = try_elide_bopomofo(rows);
    if (rows.size() > max_words) {
        std::cerr << "Dictionary exceeds max_words (" << rows.size() << " > " << max_words << ")\n";
        return 1;
    }

    std::array<uint32_t, language_count + 1> lang_start{};
    std::array<uint32_t, language_count + 1> lang_block_start{};
    std::array<uint32_t, language_count + 1> rev_lang_start{};
    for (const auto &entry : rows) ++lang_start[entry.language + 1];
    for (uint32_t l = 1; l < language_count; ++l) {
        const uint32_t n = lang_start[l + 1];
        lang_start[l + 1] = lang_start[l] + n;
        lang_block_start[l + 1] = lang_block_start[l] + (n + v4_block_size - 1) / v4_block_size;
    }

    // Build VIME_ZH lookup map to compact nineKey and initials into 4-byte alias records.
    std::unordered_map<ZhLookupKey, std::pair<uint32_t, uint64_t>, ZhLookupHash> zh_map;
    const uint32_t zh_begin = lang_start[VIME_ZH], zh_end = lang_start[VIME_ZH + 1];
    zh_map.reserve(zh_end - zh_begin);
    for (uint32_t i = zh_begin; i < zh_end; ++i) {
        const auto &e = rows[i];
        zh_map.try_emplace({e.reading, e.text, e.cost}, i - zh_begin, e.breaks);
    }

    constexpr uint32_t no_alias = UINT32_MAX;
    std::vector<uint32_t> alias_zh(rows.size(), no_alias);
    std::vector<uint8_t> alias_tmode(rows.size(), 0);
    bool nine_key_all_aliased = (lang_start[VIME_NINE_KEY + 1] > lang_start[VIME_NINE_KEY]);
    for (uint32_t i = lang_start[VIME_NINE_KEY]; i < lang_start[VIME_NINE_KEY + 1]; ++i) {
        const auto &e = rows[i];
        auto it = zh_map.find({e.reading, e.text, e.cost});
        if (it != zh_map.end() && it->second.second == e.breaks) {
            alias_zh[i] = it->second.first;
            alias_tmode[i] = 0u;
        } else {
            nine_key_all_aliased = false;
        }
    }
    for (uint32_t i = lang_start[initials]; i < lang_start[initials + 1]; ++i) {
        const auto &e = rows[i];
        if (e.key.size() < 2 || e.key.size() > 63) continue;
        const uint64_t expected_breaks = (uint64_t{1} << e.key.size()) - 2;
        if (e.breaks != expected_breaks) continue;
        auto it = zh_map.find({e.reading, e.text, e.cost});
        if (it != zh_map.end()) {
            alias_zh[i] = it->second.first;
            alias_tmode[i] = 1u;
        }
    }

    std::vector<uint32_t> reverse;
    for (uint32_t l = 1; l < language_count; ++l) {
        rev_lang_start[l] = uint32_t(reverse.size());
        if (!has_surface_index(l) || (l == VIME_NINE_KEY && nine_key_all_aliased)) continue;
        const uint32_t begin = lang_start[l], end = lang_start[l + 1];
        if (begin == end) continue;
        const size_t base = reverse.size();
        reverse.resize(base + (end - begin));
        std::iota(reverse.begin() + std::ptrdiff_t(base), reverse.end(), begin);
        std::sort(reverse.begin() + std::ptrdiff_t(base), reverse.end(), [&](uint32_t i, uint32_t j) {
            const Entry &a = rows[i], &b = rows[j];
            return std::tie(a.text, a.cost, i) < std::tie(b.text, b.cost, j);
        });
    }
    rev_lang_start[language_count] = uint32_t(reverse.size());

    // Pass 1: count non-elided strings to pick the optimal shared u24 pool.
    std::unordered_map<std::string_view, uint32_t> freq;
    freq.reserve(rows.size());
    for (uint32_t l = 1; l < language_count; ++l) {
        const uint32_t begin = lang_start[l], end = lang_start[l + 1];
        for (uint32_t i = begin; i < end; ++i) {
            const auto &e = rows[i];
            const bool is_head = ((i - begin) % v4_block_size) == 0;
            if (is_head || e.key != rows[i - 1].key) ++freq[e.key];
            if (alias_zh[i] == no_alias) {
                if (e.reading != e.key) ++freq[e.reading];
                if (e.text != e.reading) ++freq[e.text];
            }
        }
    }
    std::vector<std::pair<int64_t, std::string_view>> pool_candidates;
    pool_candidates.reserve(freq.size());
    for (const auto &[s, count] : freq) {
        const int64_t len = int64_t(s.size());
        const int64_t savings = int64_t(count) * (len - 2) - (len + 1);
        if (savings > 0) pool_candidates.emplace_back(savings, s);
    }
    std::sort(pool_candidates.begin(), pool_candidates.end(), [](const auto &a, const auto &b) {
        if (a.first != b.first) return a.first > b.first;
        return a.second < b.second;
    });

    std::vector<uint8_t> pool_data;
    std::unordered_map<std::string_view, uint32_t> pool_offset;
    pool_offset.reserve(pool_candidates.size());
    for (const auto &[savings, s] : pool_candidates) {
        (void)savings;
        if (pool_data.size() + 1 + s.size() > v4_pool_limit) break;
        pool_offset.emplace(s, uint32_t(pool_data.size()));
        pool_data.push_back(uint8_t(s.size()));
        pool_data.insert(pool_data.end(), s.begin(), s.end());
    }

    // Pass 2: encode block offsets and packed variable-length records.
    std::vector<uint32_t> block_offsets;
    block_offsets.reserve(lang_block_start[language_count]);
    std::vector<uint8_t> record_data;
    record_data.reserve(rows.size() * 20);
    for (uint32_t l = 1; l < language_count; ++l) {
        const uint32_t begin = lang_start[l], end = lang_start[l + 1];
        const bool inflected = (l == VIME_JA || l == ja_next);
        for (uint32_t i = begin; i < end; ++i) {
            const auto &e = rows[i];
            const bool is_head = ((i - begin) % v4_block_size) == 0;
            if (is_head) block_offsets.push_back(uint32_t(record_data.size()));

            const bool k_same = !is_head && e.key == rows[i - 1].key;
            auto find_pool = [&](std::string_view s, uint32_t &off) {
                auto it = pool_offset.find(s);
                if (it == pool_offset.end()) return false;
                off = it->second;
                return true;
            };
            auto emit_str = [&](uint8_t mode, uint32_t off, std::string_view s) {
                if (mode == 2u) return;
                if (mode == 1u) {
                    write24(record_data, off);
                } else {
                    record_data.push_back(uint8_t(s.size()));
                    record_data.insert(record_data.end(), s.begin(), s.end());
                }
            };

            uint32_t k_off = 0;
            const uint8_t k_mode = k_same ? 2u : (find_pool(e.key, k_off) ? 1u : 0u);
            if (alias_zh[i] != no_alias) {
                record_data.push_back(uint8_t(k_mode | (3u << 2) | (alias_tmode[i] << 4)));
                write24(record_data, alias_zh[i]);
                emit_str(k_mode, k_off, e.key);
                continue;
            }

            const bool r_same = e.reading == e.key;
            const bool t_same = e.text == e.reading;
            uint32_t r_off = 0, t_off = 0;
            const uint8_t r_mode = r_same ? 2u : (find_pool(e.reading, r_off) ? 1u : 0u);
            const uint8_t t_mode = t_same ? 2u : (find_pool(e.text, t_off) ? 1u : 0u);
            uint8_t b_mode = 0u;
            if (inflected) {
                b_mode = (!is_head && e.breaks == rows[i - 1].breaks) ? 0u : 1u;
            } else if (e.breaks == 0) {
                b_mode = 0u;
            } else if (e.breaks <= 0xFFFFu) {
                b_mode = 1u;
            } else if (e.breaks <= 0xFFFFFFFFu) {
                b_mode = 2u;
            } else {
                b_mode = 3u;
            }

            record_data.push_back(uint8_t(k_mode | (r_mode << 2) | (t_mode << 4) | (b_mode << 6)));
            if (e.cost < 0xFFFFu) {
                write16(record_data, e.cost);
            } else {
                write16(record_data, 0xFFFFu);
                write32(record_data, e.cost);
            }
            if (inflected) {
                if (b_mode == 1u) {
                    const uint32_t packed = uint32_t(e.breaks & 0xFFFu) | (uint32_t((e.breaks >> 32) & 0xFFFu) << 12);
                    write24(record_data, packed);
                }
            } else if (b_mode == 1u) {
                write16(record_data, uint32_t(e.breaks));
            } else if (b_mode == 2u) {
                write32(record_data, uint32_t(e.breaks));
            } else if (b_mode == 3u) {
                write32(record_data, uint32_t(e.breaks));
                write32(record_data, uint32_t(e.breaks >> 32));
            }

            emit_str(k_mode, k_off, e.key);
            emit_str(r_mode, r_off, e.reading);
            emit_str(t_mode, t_off, e.text);
        }
    }

    constexpr size_t fixed_header = 52 + 3 * (language_count + 1) * 4;
    const size_t base_bytes = fixed_header + block_offsets.size() * 4 + reverse.size() * 3 +
                              pool_data.size() + bpmf_data.size() + record_data.size();
    if (base_bytes > max_bytes) {
        std::cerr << "Dictionary too large\n";
        return 1;
    }

    std::vector<uint8_t> bytes;
    bytes.reserve(base_bytes);
    bytes.insert(bytes.end(), {'V', 'D', 'I', 'C'});
    write32(bytes, format_version);
    write32(bytes, uint32_t(rows.size()));
    write32(bytes, 0);
    write32(bytes, uint32_t(block_offsets.size()));
    write32(bytes, uint32_t(reverse.size()));
    write32(bytes, uint32_t(pool_data.size()));
    write32(bytes, uint32_t(record_data.size()));
    char scheme_field[16]{};
    std::memcpy(scheme_field, default_scheme.data(), default_scheme.size());
    bytes.insert(bytes.end(), scheme_field, scheme_field + 16);
    write32(bytes, uint32_t(bpmf_data.size()));
    for (uint32_t v : lang_start) write32(bytes, v);
    for (uint32_t v : lang_block_start) write32(bytes, v);
    for (uint32_t v : rev_lang_start) write32(bytes, v);
    for (uint32_t v : block_offsets) write32(bytes, v);
    for (uint32_t id : reverse) write24(bytes, id);
    bytes.insert(bytes.end(), pool_data.begin(), pool_data.end());
    bytes.insert(bytes.end(), bpmf_data.begin(), bpmf_data.end());
    bytes.insert(bytes.end(), record_data.begin(), record_data.end());

    if (argc == 4) {
        std::ifstream matrix(argv[3]);
        uint32_t width;
        if (!(matrix >> width) || !width || width > max_classes ||
            bytes.size() + 4 + 2 * size_t(width) * size_t(width) > max_bytes) return 1;
        write32(bytes, width);
        bytes.reserve(bytes.size() + 2 * size_t(width) * size_t(width));
        for (size_t i = 0; i < size_t(width) * size_t(width); ++i) {
            int cost;
            if (!(matrix >> cost) || cost < 0 || cost > 65535) return 1;
            bytes.push_back(uint8_t(cost));
            bytes.push_back(uint8_t(cost >> 8));
        }
        matrix >> std::ws;
        if (!matrix.eof() || matrix.bad()) return 1;
    }
    const auto hash = checksum(std::span<const uint8_t>(bytes).subspan(16));
    for (unsigned i = 0; i < 4; ++i) bytes[12 + i] = uint8_t(hash >> (8 * i));
    // Existing readers may still have the previous inode mapped.
    const std::string tmp = std::string(argv[2]) + ".new";
    std::ofstream file(tmp, std::ios::binary);
    file.write(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    file.close();
    if (!file || !Dictionary{}.map_file(tmp.c_str()) || std::rename(tmp.c_str(), argv[2])) {
        std::cerr << "Cannot publish dictionary\n";
        return 1;
    }
    return 0;
}
