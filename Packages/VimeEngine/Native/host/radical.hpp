#pragma once
#include <algorithm>
#include <fstream>
#include <sstream>
#include <string>
#include <string_view>
#include <vector>

namespace vime {

// Loads optional Rime radical_pinyin / vime_radical.dict.yaml sidecar for
// Chinese u-mode component lookup (e.g. umumu -> 林, uriyue -> 明).
class RadicalTable {
    struct Entry {
        std::string key;    // concatenated lowercase component pinyin (e.g. "mumu")
        std::string hanzi;  // single Hanzi character
    };
    std::vector<Entry> entries_;

public:
    bool empty() const { return entries_.empty(); }

    void parse(std::string_view content) {
        entries_.clear();
        if (auto sep = content.find("\n...\n"); sep != content.npos)
            content.remove_prefix(sep + 5);
        size_t start = 0;
        while (start < content.size()) {
            size_t end = content.find('\n', start);
            if (end == content.npos) end = content.size();
            auto line = content.substr(start, end - start);
            if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
            start = end + 1;
            if (line.empty() || line.front() == '#') continue;
            size_t tab = line.find('\t');
            if (tab == line.npos) continue;
            auto hanzi = line.substr(0, tab);
            auto rest = line.substr(tab + 1);
            if (auto tab2 = rest.find('\t'); tab2 != rest.npos) rest = rest.substr(0, tab2);
            if (hanzi.empty() || rest.empty()) continue;
            std::string key;
            key.reserve(rest.size());
            bool ok = true;
            for (char ch : rest) {
                if (ch == ' ' || ch == '\'') continue;
                if (ch >= 'A' && ch <= 'Z') ch = char(ch + 32);
                if (ch < 'a' || ch > 'z') { ok = false; break; }
                key.push_back(ch);
            }
            for (size_t i = 1; i < key.size(); ++i) {
                const char prev = key[i - 1];
                if ((prev == 'j' || prev == 'q' || prev == 'x' || prev == 'y') && key[i] == 'v')
                    key[i] = 'u';
                else if (i + 1 < key.size() && (prev == 'n' || prev == 'l') &&
                         key[i] == 'v' && key[i + 1] == 'e')
                    key[i] = 'u';
            }
            if (ok && !key.empty()) entries_.push_back({std::move(key), std::string(hanzi)});
        }
        std::stable_sort(entries_.begin(), entries_.end(),
                         [](const Entry &a, const Entry &b) { return a.key < b.key; });
    }

    bool load_file(const std::string &path) {
        std::ifstream in(path, std::ios::binary);
        if (!in) return false;
        std::ostringstream ss;
        ss << in.rdbuf();
        parse(ss.str());
        return !empty();
    }

    std::vector<std::string> lookup(std::string_view raw_after_u, size_t limit = 32) const {
        std::vector<std::string> out;
        if (entries_.empty() || raw_after_u.empty() || !limit) return out;
        std::string query;
        query.reserve(raw_after_u.size());
        for (char ch : raw_after_u) {
            if (ch == '\'') continue;
            if (ch < 'a' || ch > 'z') return out;
            query.push_back(ch);
        }
        for (size_t i = 1; i < query.size(); ++i) {
            const char prev = query[i - 1];
            if ((prev == 'j' || prev == 'q' || prev == 'x' || prev == 'y') && query[i] == 'v')
                query[i] = 'u';
            else if (i + 1 < query.size() && (prev == 'n' || prev == 'l') &&
                     query[i] == 'v' && query[i + 1] == 'e')
                query[i] = 'u';
        }
        if (query.empty()) return out;
        auto it = std::lower_bound(entries_.begin(), entries_.end(), query,
                                   [](const Entry &e, const std::string &q) { return e.key < q; });
        // Exact matches first, then prefix matches.
        for (auto cur = it; cur != entries_.end() && cur->key == query && out.size() < limit; ++cur) {
            if (std::find(out.begin(), out.end(), cur->hanzi) == out.end())
                out.push_back(cur->hanzi);
        }
        for (auto cur = it; cur != entries_.end() && cur->key.starts_with(query) && out.size() < limit; ++cur) {
            if (cur->key == query) continue;
            if (std::find(out.begin(), out.end(), cur->hanzi) == out.end())
                out.push_back(cur->hanzi);
        }
        return out;
    }
};

} // namespace vime
