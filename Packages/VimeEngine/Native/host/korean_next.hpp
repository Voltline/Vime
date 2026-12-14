#pragma once
#include "exclusions.hpp"
#include <fstream>
#include <string_view>
#include <vector>

namespace vime {
// VKL1 is the shared Vime Korean lexicon. Only the continuation index and
// referenced surfaces are used here. Composition stays in the native decoder.
class KoreanNext {
    struct Pair { uint64_t hash; std::string surface; };
    std::vector<Pair> pairs;

public:
    bool load_file(const std::string &path) {
        pairs.clear();
        std::ifstream file(path, std::ios::binary | std::ios::ate);
        if (!file) return false;
        auto length = file.tellg();
        if (length < 32 || length > 64 * 1024 * 1024) return false;
        std::vector<uint8_t> data(static_cast<size_t>(length));
        file.seekg(0);
        if (!file.read(reinterpret_cast<char *>(data.data()), length)) return false;
        return load(data);
    }

    bool load(std::span<const uint8_t> data) {
        pairs.clear();
        if (data.size() < 32 || std::string_view(reinterpret_cast<const char *>(data.data()), 4) != "VKL1")
            return false;
        auto u32 = [&](size_t i) {
            return uint32_t(data[i]) | (uint32_t(data[i + 1]) << 8) |
                   (uint32_t(data[i + 2]) << 16) | (uint32_t(data[i + 3]) << 24);
        };
        const size_t words = u32(8), count = u32(12);
        const size_t entries = u32(16), index = u32(20), strings = u32(24);
        if (u32(4) != 1 || entries != 32 || index != entries + 16ULL * words ||
            strings != index + 16ULL * count || strings > data.size()) return false;
        std::vector<Pair> parsed;
        for (size_t i = index; i < strings; i += 16) {
            const auto hash = u32(i) | (uint64_t(u32(i + 4)) << 32);
            auto word = u32(i + 8);
            if (word >= words || (!parsed.empty() && parsed.back().hash > hash)) return false;
            const size_t row = entries + 16 * word;
            const size_t size = data[row + 6] | (size_t(data[row + 7]) << 8);
            const size_t offset = u32(row + 8);
            if (!size || size > 255 || offset > data.size() - strings || size > data.size() - strings - offset)
                return false;
            std::string surface(reinterpret_cast<const char *>(data.data() + strings + offset), size);
            std::u32string chars;
            if (!decode(surface, chars) || !std::all_of(chars.begin(), chars.end(), [](char32_t c) {
                return c >= U'가' && c <= U'힣';
            })) return false;
            parsed.push_back({hash, std::move(surface)});
        }
        pairs.swap(parsed);
        return true;
    }

    template<class F> void visit(std::string_view word, F accept) const {
        if (pairs.empty()) return;
        const auto hash = ExclusionList::siphash24(reinterpret_cast<const uint8_t *>(word.data()),
            word.size(), 0x564B4C314B4F5230ULL, 0x9E3779B97F4A7C15ULL);
        auto it = std::lower_bound(pairs.begin(), pairs.end(), hash,
                                   [](const Pair &p, uint64_t value) { return p.hash < value; });
        for (; it != pairs.end() && it->hash == hash; ++it)
            if (it->surface != word) accept(it->surface);
    }
};
} // namespace vime
