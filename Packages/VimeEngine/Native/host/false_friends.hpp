#pragma once
#include <fstream>
#include <sstream>
#include <string>
#include <string_view>
#include <unordered_map>

namespace vime {

class PinyinFalseFriendsTable {
public:
    struct Entry {
        std::string meaning;
        std::string equivalent_surface;
        std::string equivalent_reading;
    };

private:
    std::unordered_map<std::string, Entry> entries_;

public:
    bool empty() const { return entries_.empty(); }

    void parse(std::string_view content) {
        entries_.clear();
        size_t start = 0;
        while (start < content.size()) {
            size_t end = content.find('\n', start);
            if (end == content.npos) end = content.size();
            auto line = content.substr(start, end - start);
            if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
            start = end + 1;
            if (line.empty() || line.front() == '#') continue;
            size_t t1 = line.find('\t');
            if (t1 == line.npos) continue;
            auto word = line.substr(0, t1);
            if (word.empty()) continue;
            size_t t2 = line.find('\t', t1 + 1);
            auto meaning = (t2 == line.npos) ? line.substr(t1 + 1) : line.substr(t1 + 1, t2 - t1 - 1);
            if (meaning.empty()) continue;
            Entry entry{std::string(meaning), {}, {}};
            if (t2 != line.npos) {
                size_t t3 = line.find('\t', t2 + 1);
                if (t3 != line.npos) {
                    auto eq = line.substr(t2 + 1, t3 - t2 - 1);
                    auto rd = line.substr(t3 + 1);
                    if (!eq.empty() && !rd.empty()) {
                        entry.equivalent_surface.assign(eq);
                        entry.equivalent_reading.assign(rd);
                    }
                }
            }
            entries_[std::string(word)] = std::move(entry);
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

    const Entry *find(std::string_view surface) const {
        auto it = entries_.find(std::string(surface));
        return it == entries_.end() ? nullptr : &it->second;
    }
};

} // namespace vime
