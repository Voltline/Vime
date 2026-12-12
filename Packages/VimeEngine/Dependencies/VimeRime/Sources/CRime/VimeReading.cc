#if defined(__ANDROID__)
#include "VimeReading.h"
#include <rime/dict/table.h>
#include <algorithm>
#include <cstring>
#include <limits>
#include <sstream>
#include <unordered_map>

// Query Rime's existing immutable table on the selection worker. No userdb,
// input session or second copy of the phrase dictionary is needed.
extern "C" char *vime_phrase_reading(const char *path, const char *text, const char *choices) {
    if (!path || !text || !choices) return nullptr;
    try {
        rime::Table table{rime::path(path)};
        if (!table.Load() || !table.metadata()) return nullptr;
        std::unordered_map<std::string, int> ids;
        for (int i = 0; i < table.metadata()->num_syllables; ++i)
            ids.emplace(table.GetSyllableById(i), i);
        std::string surface(text);
        std::vector<size_t> offsets;
        for (size_t i = 0; i < surface.size(); ++i)
            if ((surface[i] & 0xc0) != 0x80) offsets.push_back(i);
        const auto n = offsets.size();
        if (n == 0 || n > 30) return nullptr;
        offsets.push_back(surface.size());
        std::vector<std::vector<int>> alternatives(n);
        std::istringstream lines(choices);
        for (auto& row : alternatives) {
            std::string line;
            if (!std::getline(lines, line)) return nullptr;
            std::istringstream readings(line);
            for (std::string item; readings >> item;) {
                auto id = ids.find(item);
                if (id != ids.end()) row.push_back(id->second);
            }
            if (row.empty()) return nullptr;
        }
        // Prefer the fewest dictionary words, breaking ties by Rime weights.
        struct Match { int words = 100; double score = 0; std::string reading; };
        std::vector<Match> best(n + 1);
        best[n].words = 0;
        for (int start = static_cast<int>(n) - 1; start >= 0; --start) {
            rime::Code code;
            int budget = 256;
            auto visit = [&](auto&& self, int pos) -> void {
                if (pos == n || pos - start == 4) return;
                for (int id : alternatives[pos]) {
                    if (--budget < 0) return;
                    code.push_back(id);
                    const auto& tail = best[pos + 1];
                    if (tail.words < best[start].words) {
                        for (auto cursor = table.QueryPhrases(code); !cursor.exhausted(); cursor.Next()) {
                            if (code.size() > 3 && !(cursor.code() == code)) continue;
                            const auto& entry = *cursor.entry();
                            if (surface.compare(offsets[start], offsets[pos + 1] - offsets[start],
                                                table.GetEntryText(entry)) != 0) continue;
                            const double score = tail.score + entry.weight;
                            if (tail.words + 1 == best[start].words && score <= best[start].score) continue;
                            std::string pinyin;
                            for (auto syllable : code) pinyin += table.GetSyllableById(syllable);
                            best[start] = {tail.words + 1, score, pinyin + tail.reading};
                        }
                    }
                    self(self, pos + 1);
                    code.pop_back();
                }
            };
            visit(visit, start);
        }
        if (best[0].reading.empty()) return nullptr;
        return strdup((std::to_string(best[0].words) + ":" + std::to_string(best[0].score) + ":" + best[0].reading).c_str());
    } catch (...) {
        return nullptr;
    }
}
#endif
