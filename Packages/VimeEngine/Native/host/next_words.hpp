#pragma once
// Next words the user chose after a context, for Japanese suggestions.
// Mirrors the "nextWord" scope of the Swift CandidatePreferenceMemory: two
// context buckets (the last 12 characters, and the last 4 as a weaker
// backoff), evidence that halves every 30 days, recall only after repeated
// confirmations, and a short-lived exact-context memory of the latest picks.
// Contexts are stored as hashes, never as text.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <map>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace vime {
class NextWordMemory {
public:
    static constexpr double half_life = 30.0 * 24 * 60 * 60;
    static constexpr double recent_half_life = 5.0 * 60;
    static constexpr double maximum_bonus = 3.0;
    static constexpr double recent_limit = 0.6;
    static constexpr uint32_t minimum_selections = 2;
    static constexpr size_t maximum_entries = 2048;
    static constexpr size_t maximum_remembered = 3;
    static constexpr size_t maximum_recent = 32;

    void open(std::string file) {
        path = std::move(file);
        entries.clear();
        recent.clear();
        if (path.empty()) return;
        FILE *f = std::fopen(path.c_str(), "rb");
        if (!f) return;
        std::string body;
        char buffer[4096];
        for (size_t n; (n = std::fread(buffer, 1, sizeof buffer, f)) > 0;) body.append(buffer, n);
        std::fclose(f);
        std::string_view rest(body);
        if (!rest.starts_with("VIME-NEXT\t1\n")) return;
        rest.remove_prefix(12);
        while (!rest.empty()) {
            auto end = rest.find('\n');
            auto line = rest.substr(0, end);
            rest = end == rest.npos ? std::string_view{} : rest.substr(end + 1);
            std::string_view field[5];
            size_t count = 0;
            for (; count < 5 && !line.empty(); ++count) {
                auto tab = line.find('\t');
                field[count] = line.substr(0, tab);
                line = tab == line.npos ? std::string_view{} : line.substr(tab + 1);
            }
            if (count != 5 || field[0].empty() || field[1].empty() || field[1].size() > 256) continue;
            Entry e{};
            e.evidence = std::strtod(std::string(field[2]).c_str(), nullptr);
            e.confirmations = uint32_t(std::strtoul(std::string(field[3]).c_str(), nullptr, 10));
            e.at = std::strtod(std::string(field[4]).c_str(), nullptr);
            if (!std::isfinite(e.evidence) || e.evidence <= 0 || !std::isfinite(e.at)) continue;
            entries[{std::string(field[0]), std::string(field[1])}] = e;
        }
    }

    /// The user chose `word` right after `context` (the sentence so far).
    void record(std::string_view context, std::string_view word, double now) {
        if (word.empty() || word.size() > 256 || word.find_first_of("\t\n") != word.npos) return;
        const auto keys = buckets(context);
        if (keys.empty()) return; // No context-free recall: phrases must not leak into unrelated sentences.
        for (const auto &bucket : keys) {
            auto &e = entries[{bucket, std::string(word)}];
            const double instant = std::max(e.at, now);
            e.evidence = std::min(1000.0, effective(e, instant) + 1.0);
            e.confirmations = std::min<uint32_t>(1000, e.confirmations + 1);
            e.at = instant;
        }
        recent.push_back({keys.front(), std::string(word), now});
        if (recent.size() > maximum_recent) recent.erase(recent.begin());
        trim();
        save();
    }

    double score(std::string_view context, std::string_view word, double now) const {
        const auto keys = buckets(context);
        double value = recent_score(keys, word, now);
        for (size_t level = 0; level < keys.size(); ++level) {
            auto it = entries.find({keys[level], std::string(word)});
            if (it == entries.end() || it->second.confirmations < minimum_selections) continue;
            value += (level == 0 ? 1.0 : 0.25) * std::log1p(std::max(0.0, effective(it->second, now) - 1));
        }
        return std::min(maximum_bonus, value);
    }

    /// Words chosen often enough after this context, best first.
    std::vector<std::string> remembered(std::string_view context, double now) const {
        const auto keys = buckets(context);
        std::vector<std::string> words;
        auto add = [&](const std::string &word) {
            if (std::find(words.begin(), words.end(), word) == words.end()) words.push_back(word);
        };
        for (size_t level = 0; level < keys.size(); ++level) {
            for (auto it = entries.lower_bound({keys[level], {}});
                 it != entries.end() && it->first.first == keys[level]; ++it) {
                if (it->second.confirmations >= (level == 0 ? 2u : 3u) && effective(it->second, now) > 1)
                    add(it->first.second);
            }
        }
        // A pick is recalled at once, but only in its exact context.
        if (!keys.empty())
            for (const auto &r : recent)
                if (r.context == keys.front() && now - r.at <= recent_half_life * 2) add(r.word);
        std::stable_sort(words.begin(), words.end(), [&](const std::string &a, const std::string &b) {
            const double x = score(context, a, now), y = score(context, b, now);
            return x == y ? a < b : x > y;
        });
        if (words.size() > maximum_remembered) words.resize(maximum_remembered);
        return words;
    }

    /// Every word with evidence after this context, for scoring words the
    /// client generates after asking.
    std::vector<std::string> known(std::string_view context, double now) const {
        const auto keys = buckets(context);
        std::vector<std::string> words;
        for (const auto &bucket : keys)
            for (auto it = entries.lower_bound({bucket, {}}); it != entries.end() && it->first.first == bucket; ++it)
                if (std::find(words.begin(), words.end(), it->first.second) == words.end() &&
                    score(context, it->first.second, now) > 0)
                    words.push_back(it->first.second);
        return words;
    }

    void clear() {
        entries.clear();
        recent.clear();
        if (!path.empty()) std::remove(path.c_str());
    }

    size_t size() const { return entries.size(); }

    /// The tail the Swift memory keys on: the context without surrounding
    /// whitespace, its last 12 characters, and the last 4 as a backoff.
    static std::vector<std::string> buckets(std::string_view context) {
        auto is_space = [](char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; };
        while (!context.empty() && is_space(context.front())) context.remove_prefix(1);
        while (!context.empty() && is_space(context.back())) context.remove_suffix(1);
        if (context.empty()) return {};
        auto tail = [&](size_t characters) {
            size_t i = context.size();
            for (size_t n = 0; i && n < characters; ++n) {
                --i;
                while (i && (static_cast<unsigned char>(context[i]) & 0xc0) == 0x80) --i;
            }
            return context.substr(i);
        };
        const auto full = tail(12), shorter = tail(4);
        return {digest(full), "short:" + digest(shorter)};
    }

private:
    struct Entry {
        double evidence = 0;
        uint32_t confirmations = 0;
        double at = 0;
    };
    struct Recent {
        std::string context, word;
        double at;
    };
    std::string path;
    std::map<std::pair<std::string, std::string>, Entry> entries;
    std::vector<Recent> recent;

    static double effective(const Entry &e, double now) {
        return e.evidence * std::pow(0.5, std::max(0.0, now - e.at) / half_life);
    }

    double recent_score(const std::vector<std::string> &keys, std::string_view word, double now) const {
        if (keys.empty()) return 0;
        double sum = 0;
        for (const auto &r : recent)
            if (r.context == keys.front() && r.word == word)
                sum += std::pow(0.5, std::max(0.0, now - r.at) / recent_half_life);
        return std::min(recent_limit, 0.5 * sum);
    }

    /// 64-bit FNV-1a, twice with different offsets, as 32 hex digits.
    static std::string digest(std::string_view text) {
        auto fnv = [&](uint64_t hash) {
            for (unsigned char c : text) { hash ^= c; hash *= 1099511628211ull; }
            return hash;
        };
        char out[33];
        std::snprintf(out, sizeof out, "%016llx%016llx", (unsigned long long)fnv(14695981039346656037ull),
                      (unsigned long long)fnv(0x9e3779b97f4a7c15ull));
        return out;
    }

    void trim() {
        if (entries.size() <= maximum_entries) return;
        std::vector<std::pair<double, std::pair<std::string, std::string>>> order;
        order.reserve(entries.size());
        for (const auto &[key, e] : entries) order.push_back({e.at, key});
        std::sort(order.begin(), order.end());
        for (size_t i = 0; i < order.size() - maximum_entries; ++i) entries.erase(order[i].second);
    }

    void save() const {
        if (path.empty()) return;
        std::string body = "VIME-NEXT\t1\n";
        char number[64];
        for (const auto &[key, e] : entries) {
            body += key.first + "\t" + key.second + "\t";
            std::snprintf(number, sizeof number, "%.6g\t%u\t%.0f\n", e.evidence, e.confirmations, e.at);
            body += number;
        }
        const std::string temporary = path + ".tmp";
        FILE *f = std::fopen(temporary.c_str(), "wb");
        if (!f) return;
        const bool written = std::fwrite(body.data(), 1, body.size(), f) == body.size();
        if (std::fclose(f) == 0 && written) std::rename(temporary.c_str(), path.c_str());
        else std::remove(temporary.c_str());
    }
};
} // namespace vime
