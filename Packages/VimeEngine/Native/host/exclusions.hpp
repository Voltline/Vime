#pragma once
#include "dictionary.hpp"
#include <algorithm>
#include <cstdint>
#include <fstream>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace vime {

// Reads VLX1 keyed SipHash-2-4 binary tables (LearningExclusions.bin and
// PredictionBlocklist*.bin). Plaintext terms never appear in source or assets.
class ExclusionList {
    static constexpr uint64_t k0 = 0xDD14D237F99FC171ULL;
    static constexpr uint64_t k1 = 0xC869294860871512ULL;
    static constexpr size_t short_match_length = 3;
    static constexpr size_t memo_capacity = 512;
    static constexpr size_t memo_max_bytes = 64;

    std::vector<uint64_t> blocked_;
    std::vector<uint64_t> allowed_;
    std::vector<size_t> blocked_lengths_;
    std::vector<size_t> allowed_lengths_;
    mutable std::unordered_map<std::string, bool> memo_;

    static uint64_t rotl(uint64_t v, unsigned shift) { return (v << shift) | (v >> (64 - shift)); }

    static uint64_t read_le64(const uint8_t *p) {
        uint64_t v = 0;
        for (int i = 0; i < 8; ++i) v |= uint64_t(p[i]) << (8 * i);
        return v;
    }

    static uint32_t read_le32(const uint8_t *p) {
        return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
    }

    static std::vector<size_t> decode_lengths(uint64_t mask) {
        std::vector<size_t> out;
        for (size_t len = 1; len < 64; ++len)
            if (mask & (uint64_t(1) << len)) out.push_back(len);
        return out;
    }

    static bool contains(const std::vector<uint64_t> &sorted, uint64_t value) {
        return std::binary_search(sorted.begin(), sorted.end(), value);
    }

    static std::u32string normalize(std::string_view text) {
        std::u32string raw;
        if (!decode(text, raw)) return {};
        // Mirror NFKC for ASCII, fullwidth ASCII, ideographic space, and halfwidth katakana + voiced marks.
        static constexpr char32_t hw_base[59] = {
            U'・', U'ヲ', U'ァ', U'ィ', U'ゥ', U'ェ', U'ォ', U'ャ', U'ュ', U'ョ', U'ッ',
            U'ー', U'ア', U'イ', U'ウ', U'エ', U'オ', U'カ', U'キ', U'ク', U'ケ', U'コ',
            U'サ', U'シ', U'ス', U'セ', U'ソ', U'タ', U'チ', U'ツ', U'テ', U'ト', U'ナ',
            U'ニ', U'ヌ', U'ネ', U'ノ', U'ハ', U'ヒ', U'フ', U'ヘ', U'ホ', U'マ', U'ミ',
            U'ム', U'メ', U'モ', U'ヤ', U'ユ', U'ヨ', U'ラ', U'リ', U'ル', U'レ', U'ロ',
            U'ワ', U'ン', U'゛', U'゜'
        };
        std::u32string out;
        out.reserve(raw.size());
        for (char32_t c : raw) {
            if (c >= 0xFF01 && c <= 0xFF5E) c -= 0xFEE0;
            else if (c == 0x3000) c = ' ';
            else if (c >= 0xFF65 && c <= 0xFF9F) {
                if (c == 0xFF9E && !out.empty()) {
                    char32_t &prev = out.back();
                    if (prev == U'カ' || prev == U'キ' || prev == U'ク' || prev == U'ケ' || prev == U'コ' ||
                        prev == U'サ' || prev == U'シ' || prev == U'ス' || prev == U'セ' || prev == U'ソ' ||
                        prev == U'タ' || prev == U'チ' || prev == U'ツ' || prev == U'テ' || prev == U'ト' ||
                        prev == U'ハ' || prev == U'ヒ' || prev == U'フ' || prev == U'ヘ' || prev == U'ホ') {
                        prev += 1;
                        continue;
                    } else if (prev == U'ウ') {
                        prev = U'ヴ';
                        continue;
                    } else if (prev == U'ワ') {
                        prev = U'ヷ';
                        continue;
                    } else if (prev == U'ヲ') {
                        prev = U'ヺ';
                        continue;
                    }
                } else if (c == 0xFF9F && !out.empty()) {
                    char32_t &prev = out.back();
                    if (prev == U'ハ' || prev == U'ヒ' || prev == U'フ' || prev == U'ヘ' || prev == U'ホ') {
                        prev += 2;
                        continue;
                    }
                }
                c = hw_base[c - 0xFF65];
            }
            if (c >= 'A' && c <= 'Z') c += 32;
            out.push_back(c);
        }
        return out;
    }

    static std::vector<std::pair<size_t, size_t>> find_occurrences(
        const std::vector<uint64_t> &table, const std::vector<size_t> &lengths,
        const std::string &bytes, const std::vector<size_t> &offsets) {
        const size_t count = offsets.size() - 1;
        std::vector<std::pair<size_t, size_t>> found;
        for (size_t start = 0; start < count; ++start) {
            for (size_t len : lengths) {
                const size_t end = start + len;
                if (end > count) break;
                const uint64_t h = siphash24(
                    reinterpret_cast<const uint8_t *>(bytes.data() + offsets[start]),
                    offsets[end] - offsets[start]);
                if (contains(table, h)) found.emplace_back(start, end);
            }
        }
        return found;
    }

    bool compute_matches(std::string_view text) const {
        auto scalars = normalize(text);
        if (scalars.empty()) return false;
        std::string bytes;
        bytes.reserve(scalars.size() * 3);
        std::vector<size_t> offsets;
        offsets.reserve(scalars.size() + 1);
        offsets.push_back(0);
        for (char32_t c : scalars) {
            bytes += encode(std::u32string_view(&c, 1));
            offsets.push_back(bytes.size());
        }
        bool computed_everyday = false;
        std::vector<std::pair<size_t, size_t>> everyday;
        for (size_t start = 0; start < scalars.size(); ++start) {
            for (size_t len : blocked_lengths_) {
                const size_t end = start + len;
                if (end > scalars.size()) break;
                const uint64_t h = siphash24(
                    reinterpret_cast<const uint8_t *>(bytes.data() + offsets[start]),
                    offsets[end] - offsets[start]);
                if (!contains(blocked_, h)) continue;
                if (len > short_match_length) return true;
                if (!computed_everyday) {
                    everyday = find_occurrences(allowed_, allowed_lengths_, bytes, offsets);
                    computed_everyday = true;
                }
                bool cut = false;
                for (auto [ws, we] : everyday) {
                    if ((ws < start && we > start && we < end) ||
                        (ws > start && ws < end && we > end)) {
                        cut = true;
                        break;
                    }
                }
                if (!cut) return true;
            }
        }
        return false;
    }

public:
    static uint64_t siphash24(const uint8_t *data, size_t len, uint64_t key0 = k0, uint64_t key1 = k1) {
        uint64_t v0 = key0 ^ 0x736F6D6570736575ULL;
        uint64_t v1 = key1 ^ 0x646F72616E646F6DULL;
        uint64_t v2 = key0 ^ 0x6C7967656E657261ULL;
        uint64_t v3 = key1 ^ 0x7465646279746573ULL;
        auto round = [&] {
            v0 += v1; v1 = rotl(v1, 13); v1 ^= v0; v0 = rotl(v0, 32);
            v2 += v3; v3 = rotl(v3, 16); v3 ^= v2;
            v0 += v3; v3 = rotl(v3, 21); v3 ^= v0;
            v2 += v1; v1 = rotl(v1, 17); v1 ^= v2; v2 = rotl(v2, 32);
        };
        size_t i = 0;
        while (len - i >= 8) {
            uint64_t m = read_le64(data + i);
            v3 ^= m; round(); round(); v0 ^= m;
            i += 8;
        }
        uint64_t last = uint64_t(len & 0xFF) << 56;
        for (size_t k = 0; k < len - i; ++k) last |= uint64_t(data[i + k]) << (8 * k);
        v3 ^= last; round(); round(); v0 ^= last;
        v2 ^= 0xFF;
        round(); round(); round(); round();
        return v0 ^ v1 ^ v2 ^ v3;
    }

    bool available() const { return !blocked_.empty(); }

    void clear() {
        blocked_.clear();
        allowed_.clear();
        blocked_lengths_.clear();
        allowed_lengths_.clear();
        memo_.clear();
    }

    bool load_bytes(const uint8_t *data, size_t size) {
        clear();
        constexpr size_t header = 28;
        if (!data || size < header || std::string_view(reinterpret_cast<const char *>(data), 4) != "VLX1")
            return false;
        const size_t blocked_count = read_le32(data + 4);
        const size_t allowed_count = read_le32(data + 8);
        const uint64_t blocked_mask = read_le64(data + 12);
        const uint64_t allowed_mask = read_le64(data + 20);
        if (size != header + 8 * (blocked_count + allowed_count)) return false;
        blocked_.reserve(blocked_count);
        allowed_.reserve(allowed_count);
        for (size_t i = 0; i < blocked_count; ++i)
            blocked_.push_back(read_le64(data + header + 8 * i));
        for (size_t i = 0; i < allowed_count; ++i)
            allowed_.push_back(read_le64(data + header + 8 * (blocked_count + i)));
        blocked_lengths_ = decode_lengths(blocked_mask);
        allowed_lengths_ = decode_lengths(allowed_mask);
        return available();
    }

    bool load_file(const std::string &path) {
        std::ifstream in(path, std::ios::binary | std::ios::ate);
        if (!in) return false;
        auto size = in.tellg();
        if (size < 28 || size > 16 * 1024 * 1024) return false;
        std::vector<uint8_t> buf(static_cast<size_t>(size));
        in.seekg(0);
        if (!in.read(reinterpret_cast<char *>(buf.data()), size)) return false;
        return load_bytes(buf.data(), buf.size());
    }

    static std::vector<uint8_t> encode_table(const std::vector<std::string> &blocked_words,
                                             const std::vector<std::string> &allowed_words) {
        auto build = [](const std::vector<std::string> &words) {
            std::vector<uint64_t> hashes;
            uint64_t mask = 0;
            for (const auto &w : words) {
                auto scalars = normalize(w);
                if (scalars.empty() || scalars.size() >= 64) continue;
                auto utf8 = encode(scalars);
                hashes.push_back(siphash24(reinterpret_cast<const uint8_t *>(utf8.data()), utf8.size()));
                mask |= uint64_t(1) << scalars.size();
            }
            std::sort(hashes.begin(), hashes.end());
            hashes.erase(std::unique(hashes.begin(), hashes.end()), hashes.end());
            return std::pair{std::move(hashes), mask};
        };
        auto [b, bm] = build(blocked_words);
        auto [a, am] = build(allowed_words);
        std::vector<uint8_t> out;
        out.reserve(28 + 8 * (b.size() + a.size()));
        out.push_back('V');
        out.push_back('L');
        out.push_back('X');
        out.push_back('1');
        auto put32 = [&](uint32_t v) { for (int i = 0; i < 4; ++i) out.push_back(uint8_t((v >> (8 * i)) & 0xFF)); };
        auto put64 = [&](uint64_t v) { for (int i = 0; i < 8; ++i) out.push_back(uint8_t((v >> (8 * i)) & 0xFF)); };
        put32(uint32_t(b.size()));
        put32(uint32_t(a.size()));
        put64(bm);
        put64(am);
        for (uint64_t h : b) put64(h);
        for (uint64_t h : a) put64(h);
        return out;
    }

    bool matches(std::string_view text) const {
        if (!available() || text.empty()) return false;
        if (text.size() > memo_max_bytes) return compute_matches(text);
        std::string key(text);
        if (auto it = memo_.find(key); it != memo_.end()) return it->second;
        bool ans = compute_matches(text);
        if (memo_.size() >= memo_capacity) memo_.clear();
        memo_.emplace(std::move(key), ans);
        return ans;
    }
};

} // namespace vime
