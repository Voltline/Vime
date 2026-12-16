#include "english.hpp"
#include <array>
#include <cmath>

namespace vime {
namespace {
using P = vime_point;
using Layout = std::array<P, 26>;

bool upper(char c) { return c >= 'A' && c <= 'Z'; }
bool lower(char c) { return c >= 'a' && c <= 'z'; }

std::string normalize(std::string_view text) {
    std::string key;
    for (char c : text) {
        if (upper(c)) key += char(c + 32);
        if (lower(c)) key += c;
    }
    return key;
}

void offer(std::vector<Suggestion> &items, Suggestion candidate) {
    constexpr size_t limit = 8;
    if (items.size() == limit && items.back().cost < candidate.cost) return;
    const auto same = std::find_if(items.begin(), items.end(), [&](const auto &s) {
        return s.text == candidate.text;
    });
    if (same != items.end()) {
        if (same->cost <= candidate.cost) return;
        items.erase(same);
    }
    auto pos = std::lower_bound(items.begin(), items.end(), candidate, [](const auto &a, const auto &b) {
        return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
    });
    items.insert(pos, std::move(candidate));
    if (items.size() > limit) items.pop_back();
}

bool valid(P p) {
    return std::isfinite(p.x) && std::isfinite(p.y) && std::abs(p.x) <= 100 && std::abs(p.y) <= 100;
}
bool layout(Layout &out, const P *centres) {
    if (centres) {
        std::copy_n(centres, out.size(), out.begin());
        return std::all_of(out.begin(), out.end(), valid);
    }
    constexpr std::string_view rows[] = {"qwertyuiop", "asdfghjkl", "zxcvbnm"};
    constexpr float origins[] = {0, 0.5f, 1.5f};
    for (size_t i = 0; i < 3; ++i)
        for (size_t j = 0; j < rows[i].size(); ++j)
            out[rows[i][j] - 'a'] = {origins[i] + float(j), float(i)};
    return true;
}
double squared(P a, P b) {
    const double x = a.x - b.x, y = a.y - b.y;
    return x*x + y*y;
}

using Trace = std::array<P, 32>;
double length(std::span<const P> path) {
    double total = 0;
    for (size_t i = 1; i < path.size(); ++i) total += std::sqrt(squared(path[i-1], path[i]));
    return total;
}

Trace sample(std::span<const P> points, double total) {
    Trace trace;
    trace.front() = points.front();
    trace.back() = points.back();
    double start = 0;
    size_t i = 1;
    for (size_t j = 1; j + 1 < trace.size(); ++j) {
        const auto target = total * j / (trace.size() - 1);
        while (i < points.size()) {
            P a = points[i - 1], b = points[i];
            double segment = std::sqrt(squared(a, b));
            if (segment > 0 && start + segment >= target) {
                float t = float((target - start) / segment);
                trace[j] = {a.x + t * (b.x - a.x), a.y + t * (b.y - a.y)};
                break;
            }
            start += segment;
            ++i;
        }
        if (i == points.size()) trace[j] = points.back();
    }
    return trace;
}
} // namespace

std::string contraction(std::string_view word) {
    // Only unambiguous spellings. Leave real words like "cant", "ill" and "were" alone.
    static constexpr std::string_view forms[] = {
        "I'm", "I've", "don't", "doesn't", "didn't", "isn't", "aren't", "wasn't", "weren't",
        "haven't", "hasn't", "hadn't", "couldn't", "shouldn't", "wouldn't", "mustn't", "needn't",
        "ain't", "that's", "what's", "there's", "here's", "where's", "who's", "how's", "you're",
        "they're", "you've", "we've", "they've", "could've", "should've", "would've", "you'll",
        "they'll", "you'd", "they'd", "it'd", "she's", "he'd"
    };
    if (word == "i") return "I";
    if (word.size() < 2 || word.size() > 9) return {};
    auto key = normalize(word);
    if (key.size() != word.size()) return {};
    for (auto form : forms) {
        if (form.size() != word.size() + 1 || normalize(form) != key) continue;
        std::string text(form);
        bool caps = std::all_of(word.begin(), word.end(), upper);
        for (size_t i = 0; i < text.size(); ++i)
            if (lower(text[i]) && (caps || (!i && upper(word.front())))) text[i] -= 32;
        return text;
    }
    return {};
}

WordHints english_word(const Dictionary &dict, std::string_view word) {
    WordHints hints;
    if (word.size() < 2 || word.size() > max_reading) return hints;
    std::string prefix(word);
    for (char &c : prefix) {
        if (upper(c)) c += 32;
        if (!lower(c) && c != '\'') return hints;
    }
    auto key = normalize(prefix);
    if (key.empty()) return hints;
    dict.lookup(emoji, key, false, false, [&](const Word &entry) {
        auto &list = hints.emoji;
        if (std::find(list.begin(), list.end(), entry.text) == list.end()) list.emplace_back(entry.text);
        return list.size() < 2;
    });
    // Unlike spelling correction, the panel shows literal prefix matches in frequency order.
    std::vector<std::pair<uint32_t, std::string_view>> best;
    dict.lookup(latin, key, false, true, [&](const Word &entry) {
        if (normalize(entry.text) == key) return true;
        auto it = entry.text.begin();
        bool matches = true;
        for (char c : prefix) {
            while (it != entry.text.end() && !lower(*it) && !upper(*it) && *it != '\'') ++it;
            if (it == entry.text.end()) { matches = false; break; }
            char lc = upper(*it) ? char(*it + 32) : *it;
            if (lc != c) { matches = false; break; }
            ++it;
        }
        if (!matches) return true;
        auto choice = std::pair{entry.cost, entry.text};
        auto at = std::lower_bound(best.begin(), best.end(), choice);
        if (at != best.end() || best.size() < 3) {
            best.insert(at, choice);
            if (best.size() > 3) best.pop_back();
        }
        return true;
    });
    bool caps = key.size() >= 2 && std::none_of(word.begin(), word.end(), lower);
    for (auto &choice : best) {
        auto &text = hints.completions.emplace_back(choice.second);
        for (size_t i = 0; i < text.size(); ++i)
            if (lower(text[i]) && (caps || (!i && upper(word.front())))) text[i] -= 32;
    }
    return hints;
}

void English::type(std::string_view text) {
    for (char c : text) {
        if (lower(c) || upper(c) || c == '\'') {
            if (prefix.size() == 32) { prefix.clear(); literal_only = true; }
            if (!literal_only) prefix += c;
        } else {
            prefix.clear();
            literal_only = c == '@' || c == '/' || c == '.' || c == ':' ||
                           (literal_only && c != ' ');
        }
    }
}

std::vector<Suggestion> English::complete(const Dictionary &dict) const {
    std::vector<Suggestion> out;
    auto key = normalize(prefix);
    if (key.size() < 2) return out;
    bool caps = std::count_if(prefix.begin(), prefix.end(), upper) >= 2 &&
                std::none_of(prefix.begin(), prefix.end(), lower);
    auto add = [&](const Word &word, uint32_t flags, uint32_t penalty) {
        std::string text(word.text);
        for (size_t i = 0; i < text.size(); ++i)
            if (lower(text[i]) && (caps || (i == 0 && upper(prefix.front())))) text[i] -= 32;
        if (text == prefix) return;
        offer(out, {std::move(text), std::string(word.key), word.cost + penalty, flags});
    };
    dict.lookup(latin, key, false, true, [&](const Word &word) {
        if (word.key.size() >= key.size())
            add(word, VIME_COMPLETION, uint32_t(word.key.size() - key.size()) * 300);
        return true;
    });
    if (key.size() >= 3 && key.size() <= 20) {
        auto check = [&](const std::string &other, uint32_t penalty) {
            dict.lookup(latin, other, false, false, [&](const Word &word) {
                add(word, VIME_SPELLING, penalty);
                return true;
            });
        };
        for (size_t i = 0; i < key.size(); ++i) {
            if (i + 1 < key.size() && key[i] != key[i + 1]) {
                auto copy = key;
                std::swap(copy[i], copy[i + 1]);
                check(copy, 1300);
            }
            check(std::string(key).erase(i, 1), 3400);
        }
    }
    return out;
}

char English::touch(const Dictionary &dict, P point, const P *centres) const {
    Layout keys;
    if (!valid(point) || !layout(keys, centres)) return 0;
    auto stem = normalize(prefix);
    char best = 0;
    double score = 2;
    for (size_t i = 0; i < keys.size(); ++i) {
        double cost = squared(point, keys[i]);
        if (cost > 1.44) continue;
        char letter = char('a' + i);
        if (!stem.empty()) {
            bool possible = false;
            dict.lookup(latin, stem + letter, false, true, [&](const Word &) {
                possible = true;
                return false;
            });
            if (!possible) cost += 0.15;
        }
        if (cost < score) { best = letter; score = cost; }
    }
    return best;
}

std::vector<Suggestion> glide(const Dictionary &dict, std::span<const P> points, const P *centres) {
    Layout keys;
    if (!layout(keys, centres) || !std::all_of(points.begin(), points.end(), valid)) return {};
    const auto distance = length(points);
    if (distance < 0.5) return {};
    const auto observed = sample(points, distance);
    struct Ranked { Suggestion item; uint32_t dict_cost; };
    std::vector<Ranked> pool;
    constexpr size_t pool_limit = 12;
    auto push = [&](Suggestion cand, uint32_t dict_cost) {
        if (pool.size() == pool_limit && pool.back().item.cost < cand.cost) return;
        auto same = std::find_if(pool.begin(), pool.end(), [&](const Ranked &r) {
            return r.item.text == cand.text;
        });
        if (same != pool.end()) {
            if (same->item.cost <= cand.cost) return;
            pool.erase(same);
        }
        auto pos = std::lower_bound(pool.begin(), pool.end(), cand.cost, [](const Ranked &a, uint32_t cost) {
            return a.item.cost < cost;
        });
        pool.insert(pos, {std::move(cand), dict_cost});
        if (pool.size() > pool_limit) pool.pop_back();
    };
    auto score_strokes = [&](std::span<const P> strokes, double start, double last) -> double {
        const auto total = length(strokes);
        if (total < 0.5 || std::abs(total - distance) > 2 + distance * 0.5) return 1e9;
        const auto expected = sample(strokes, total);
        double error = 0;
        for (size_t i = 0; i < observed.size(); ++i) error += squared(observed[i], expected[i]);
        return (start + last) * 2 + error / observed.size() + std::abs(total - distance) * 0.05;
    };
    for (size_t first = 0; first < keys.size(); ++first) {
        const auto start = squared(points.front(), keys[first]);
        if (start > 1.44) continue;
        const char letter = char('a' + first);
        dict.lookup(latin, {&letter, 1}, false, true, [&](const Word &word) {
            if (word.key.size() < 2 || word.key.size() > 32) return true;
            auto last = squared(points.back(), keys[word.key.back() - 'a']);
            if (last > 1.44) return true;
            std::array<P, 32> path;
            bool has_double = false;
            for (size_t i = 0; i < word.key.size(); ++i) {
                path[i] = keys[word.key[i] - 'a'];
                if (i && word.key[i] == word.key[i - 1]) has_double = true;
            }
            double cost = score_strokes(std::span(path).first(word.key.size()), start, last);
            if (has_double) {
                std::vector<P> looped;
                looped.reserve(word.key.size() * 2 + 12);
                for (size_t i = 0; i < word.key.size(); ++i) {
                    const P center = keys[word.key[i] - 'a'];
                    if (i && word.key[i] == word.key[i - 1]) {
                        constexpr float d = 0.25f;
                        looped.push_back({center.x + d, center.y + d});
                        looped.push_back({center.x + d, center.y - d});
                        looped.push_back({center.x - d, center.y - d});
                        looped.push_back({center.x - d, center.y + d});
                    } else {
                        looped.push_back(center);
                    }
                }
                cost = std::min(cost, score_strokes(looped, start, last));
            }
            if (cost < 4.5) push({std::string(word.text), std::string(word.key),
                                   uint32_t(std::lround(cost * 10000)) + word.cost / 15, VIME_GLIDE}, word.cost);
            return true;
        });
    }
    std::vector<Suggestion> results;
    results.reserve(8);
    for (size_t i = 0; i < pool.size() && results.size() < 8; ++i) {
        if (i > 0 && !pool[i].item.text.empty() && upper(pool[i].item.text[0]) && pool[i].dict_cost > 12600)
            continue;
        results.push_back(std::move(pool[i].item));
    }
    return results;
}
} // namespace vime

extern "C" int32_t vime_glide_needs_space(const char *before) {
    if (!before) return 0;
    std::string_view text(before);
    if (text.empty()) return 0;
    if (text.back() == '"' || text.back() == '\'') text.remove_suffix(1);
    if (text.empty() || std::string_view(" \n\r\t([{/\\-@").find(text.back()) != text.npos) return 0;
    return !(text.ends_with("“") || text.ends_with("‘") || text.ends_with("（") ||
             text.ends_with("【") || text.ends_with("《") || text.ends_with("「") ||
             text.ends_with("『") || text.ends_with("—") || text.ends_with("　"));
}
