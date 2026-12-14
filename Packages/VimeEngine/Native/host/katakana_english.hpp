#pragma once
#include <fstream>
#include <sstream>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace vime {

class KatakanaEnglishTable {
    std::unordered_map<std::string, std::string> hints_;
    std::unordered_map<std::string, std::vector<std::string>> katakana_;

public:
    bool empty() const { return hints_.empty() && katakana_.empty(); }

    void parse(std::string_view content) {
        hints_.clear();
        katakana_.clear();
        size_t start = 0;
        while (start < content.size()) {
            size_t end = content.find('\n', start);
            if (end == content.npos) end = content.size();
            auto line = content.substr(start, end - start);
            if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
            start = end + 1;
            size_t t1 = line.find('\t');
            if (t1 == line.npos) continue;
            size_t t2 = line.find('\t', t1 + 1);
            if (t2 == line.npos || line.find('\t', t2 + 1) != line.npos) continue;
            auto kind = line.substr(0, t1);
            auto key = line.substr(t1 + 1, t2 - t1 - 1);
            auto value = line.substr(t2 + 1);
            if (key.empty() || value.empty()) continue;
            if (kind == "H") {
                hints_[std::string(key)] = std::string(value);
            } else if (kind == "T") {
                std::vector<std::string> items;
                size_t p = 0;
                while (p <= value.size()) {
                    size_t bar = value.find('|', p);
                    auto piece = (bar == value.npos) ? value.substr(p) : value.substr(p, bar - p);
                    if (!piece.empty()) items.emplace_back(piece);
                    if (bar == value.npos) break;
                    p = bar + 1;
                }
                if (!items.empty()) katakana_[std::string(key)] = std::move(items);
            }
        }
    }

    bool load_file(const std::string &path) {
        std::ifstream in(path, std::ios::binary);
        if (!in) return false;
        std::ostringstream ss;
        ss << in.rdbuf();
        parse(ss.str());
        return !empty();
    }

    std::string_view hint(std::string_view text) const {
        auto it = hints_.find(std::string(text));
        return it == hints_.end() ? std::string_view{} : std::string_view(it->second);
    }

    std::string_view first_katakana(std::string_view ascii_letters) const {
        if (ascii_letters.size() < 2) return {};
        std::string lower;
        lower.reserve(ascii_letters.size());
        for (char c : ascii_letters) {
            if (c >= 'A' && c <= 'Z') lower.push_back(char(c + 32));
            else if (c >= 'a' && c <= 'z') lower.push_back(c);
            else return {};
        }
        auto it = katakana_.find(lower);
        if (it == katakana_.end() || it->second.empty()) return {};
        return it->second.front();
    }

    // Mirrors EnglishKatakanaCandidates: true when preedit has no ASCII letters
    // before the trailing pending ASCII consonant(s).
    static bool is_plausible_romaji(std::string_view preedit) {
        size_t end = preedit.size();
        while (end > 0) {
            unsigned char ch = static_cast<unsigned char>(preedit[end - 1]);
            if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) --end;
            else break;
        }
        for (size_t i = 0; i < end; ++i) {
            unsigned char ch = static_cast<unsigned char>(preedit[i]);
            if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) return false;
        }
        return true;
    }
};

} // namespace vime
