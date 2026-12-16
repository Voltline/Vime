#include "chinese.hpp"
#include "mandarin.hpp"
#include <array>
#include <cmath>

namespace vime {
bool chinese_layout(uint32_t language) {
    return language == VIME_ZH || (language >= VIME_NINE_KEY && language <= VIME_JYUTPING);
}

void lookup_mixed_initials(const Dictionary &dict, std::string_view keys, uint64_t required,
                           const Dictionary::Visitor &visit) {
    // Prefer a whole syllable to a shorter split. An explicit apostrophe is
    // a hard boundary, recorded from the right in the input key mask.
    constexpr size_t limit = 8;
    const std::string_view original_keys = keys;
    std::string_view parts[limit];
    char initials_key[limit];
    size_t count = 0;
    size_t full = 0, abbreviated = 0, last_abbr = limit;
    bool has_multi = false;
    const auto &valid = pinyin::mandarin_input_syllables();
    auto norm_part = [](std::string_view p) {
        std::string s(p);
        if (s.size() >= 2 && (s[0] == 'j' || s[0] == 'q' || s[0] == 'x' || s[0] == 'y') && s[1] == 'v')
            s[1] = 'u';
        else if (s == "lue") s = "lve";
        else if (s == "nue") s = "nve";
        return s;
    };
    auto is_opening = [&](std::string_view p) {
        if (p == "zh" || p == "ch" || p == "sh") return true;
        const auto np = norm_part(p);
        for (auto s : valid) if (s.size() > np.size() && s.starts_with(np)) return true;
        return false;
    };
    while (!keys.empty()) {
        if (count == limit) return;
        size_t max_w = 1;
        while (max_w < keys.size() && max_w < 6 && !(required & (uint64_t{1} << (keys.size() - max_w))))
            ++max_w;
        size_t width = max_w;
        while (width > 1 && !valid.contains(norm_part(keys.substr(0, width)))) --width;
        if (width > 1) {
            ++full;
        } else {
            size_t pref = std::min<size_t>(max_w, 5);
            while (pref > 1 && !is_opening(keys.substr(0, pref))) --pref;
            if (pref > 1) {
                width = pref;
                has_multi = true;
                last_abbr = count;
                ++abbreviated;
            } else {
                if (!valid.contains(keys.substr(0, 1))) {
                    last_abbr = count;
                    ++abbreviated;
                }
            }
        }
        parts[count] = keys.substr(0, width);
        initials_key[count++] = keys.front();
        keys.remove_prefix(width);
    }
    if (!abbreviated || (!full && (!has_multi || count < 2))) return;
    // Bound work for common initial codes. Verify every syllable prefix:
    // the initials alone would also match unrelated readings.
    unsigned scanned = 0;
    auto check_word = [&](const Word &word, unsigned cap) -> bool {
        if (++scanned > cap) return false;
        auto reading = word.reading;
        for (size_t i = 0; i < count; ++i) {
            const auto end = reading.find(' ');
            if ((end == reading.npos) != (i + 1 == count)) return true;
            const auto part = norm_part(parts[i]);
            const auto syl = reading.substr(0, end);
            if (!syl.starts_with(part)) return true;
            if (part.size() > 1 && valid.contains(part) && syl != part) return true;
            if (part.size() == 1 && (part[0] == 'z' || part[0] == 'c' || part[0] == 's') &&
                !valid.contains(part) && syl.size() > 1 && syl[1] == 'h' && !full)
                return true;
            if (end != reading.npos) reading.remove_prefix(end + 1);
        }
        // Two or more fully typed syllables identify a phrase more reliably
        // than a new split into a short word and a two-letter abbreviation.
        auto match = word;
        match.cost += full >= 2 && abbreviated == 1 ? 1000 : full ? 4000 : 3000;
        return visit(match);
    };
    if (!required && abbreviated == 1 && count >= 2 && last_abbr == count - 1) {
        dict.lookup(VIME_ZH, original_keys, false, true, [&](const Word &word) {
            return check_word(word, 1024);
        });
        scanned = 0;
    }
    dict.lookup(initials, {initials_key, count}, false, false, [&](const Word &word) {
        return check_word(word, 2048);
    });
}

// Positions are byte offsets of complete Unicode scalars in validated text.
static std::vector<size_t> boundaries(std::string_view text) {
    std::vector<size_t> offsets;
    for (size_t i = 0; i < text.size(); ++i)
        if ((static_cast<unsigned char>(text[i]) & 0xc0) != 0x80) offsets.push_back(i);
    offsets.push_back(text.size());
    return offsets;
}

static std::string replace_longest(const Dictionary &dict, std::string_view text, uint32_t table) {
    const auto offsets = boundaries(text);
    std::string output;
    for (size_t i = 0; i + 1 < offsets.size();) {
        size_t matched = i;
        std::string_view replacement;
        for (size_t end = i + 1; end < offsets.size() && end - i <= max_reading; ++end) {
            const auto prefix = text.substr(offsets[i], offsets[end] - offsets[i]);
            bool longer = false;
            dict.lookup(table, prefix, false, true, [&](const Word &entry) {
                if (prefix == entry.key) {
                    matched = end;
                    replacement = entry.text;
                    return true;
                }
                longer = true;
                return false;
            });
            if (!longer) break;
        }
        if (matched == i) {
            output.append(text.substr(offsets[i], offsets[i + 1] - offsets[i]));
            ++i;
        } else {
            output.append(replacement);
            i = matched;
        }
    }
    return output;
}

std::string convert(const Dictionary &dict, std::string_view text, uint32_t script) {
    if (script == VIME_ORIGINAL) return std::string(text);
    if (script == VIME_SIMPLIFIED) return replace_longest(dict, text, t2s);
    if (script == VIME_HONG_KONG) return replace_longest(dict, text, hk);
    auto result = replace_longest(dict, text, s2t);
    if (script == VIME_TAIWAN)
        return replace_longest(dict, replace_longest(dict, result, tw), twvar);
    return result;
}

static std::string keep_written_japanese_kana(std::string_view surface, std::string_view reading) {
    std::u32string chars, spoken;
    if (!decode(surface, chars) || !decode(reading, spoken) || chars.empty() || spoken.empty()) return {};
    auto is_kana = [](char32_t c) {
        return (c >= U'ぁ' && c <= U'ゖ') || (c >= U'ァ' && c <= U'ヶ') || c == U'ー';
    };
    struct Run { bool kana; std::u32string text; };
    std::vector<Run> runs;
    for (char32_t c : chars) {
        const bool k = is_kana(c);
        if (!runs.empty() && runs.back().kana == k) runs.back().text.push_back(c);
        else runs.push_back({k, {c}});
    }
    if (std::none_of(runs.begin(), runs.end(), [](const Run &r) { return r.kana; })) return {};
    auto to_hira = [](char32_t c) -> char32_t {
        return (c >= U'ァ' && c <= U'ヶ') ? char32_t(c - 0x60) : c;
    };
    auto matches = [](char32_t written, char32_t said) {
        return written == said ||
               (written == U'ー' && std::u32string_view(U"あいうえおぁぃぅぇぉ").find(said) != std::u32string_view::npos);
    };
    auto align = [&](auto &self, size_t run_idx, size_t pos, std::u32string &out) -> bool {
        if (run_idx == runs.size()) return pos == spoken.size();
        if (runs[run_idx].kana) {
            std::u32string written;
            written.reserve(runs[run_idx].text.size());
            for (char32_t c : runs[run_idx].text) written.push_back(to_hira(c));
            if (pos + written.size() > spoken.size()) return false;
            for (size_t k = 0; k < written.size(); ++k)
                if (!matches(written[k], spoken[pos + k])) return false;
            const size_t saved = out.size();
            out.append(written);
            if (self(self, run_idx + 1, pos + written.size(), out)) return true;
            out.resize(saved);
            return false;
        }
        for (size_t end = pos + 1; end <= spoken.size(); ++end) {
            const size_t saved = out.size();
            out.append(spoken, pos, end - pos);
            if (self(self, run_idx + 1, end, out)) return true;
            out.resize(saved);
        }
        return false;
    };
    std::u32string result;
    if (!align(align, 0, 0, result)) return {};
    return encode(result);
}

RetypeResult retype_scored(const Dictionary &dict, uint32_t language, std::string_view text, bool reading) {
    if (language == VIME_SHUANGPIN && dict.uses_scheme()) {
        auto phonetic = retype_scored(dict, VIME_ZH, text, true);
        if (!reading && !phonetic.keys.empty()) phonetic.keys = dict.encode_reading(phonetic.keys);
        return phonetic;
    }
    if (language == VIME_BOPOMOFO && dict.uses_bopomofo()) {
        auto phonetic = retype_scored(dict, VIME_ZH, text, true);
        if (!reading && !phonetic.keys.empty()) phonetic.keys = dict.encode_bopomofo(phonetic.keys);
        return phonetic;
    }
    if (language == VIME_NINE_KEY && !dict.has_surface(VIME_NINE_KEY)) {
        auto phonetic = retype_scored(dict, VIME_ZH, text, reading);
        if (!reading) {
            static constexpr char t9[] = "22233344455566677778889999";
            for (char &c : phonetic.keys)
                if (c >= 'a' && c <= 'z') c = t9[c - 'a'];
        }
        return phonetic;
    }
    std::u32string symbols;
    if (text.empty() || text.size() > 4 * max_input || !decode(text, symbols) ||
        symbols.size() > max_input) return {};
    const auto offsets = boundaries(text);
    // A cheap suffix can have a high cost at a word boundary. Preserve the
    // best path for each right class until the following word is known.
    struct Match { uint64_t cost; uint32_t right; uint32_t words; std::string keys; };
    std::vector<std::vector<Match>> best(offsets.size());
    best[0].push_back({0, 0, 0, {}});
    for (size_t i = 0; i + 1 < offsets.size(); ++i) {
        if (best[i].empty()) continue;
        for (size_t j = i + 1; j < offsets.size(); ++j) {
            const auto prefix = text.substr(offsets[i], offsets[j] - offsets[i]);
            bool longer = false;
            dict.lookup(language, prefix, true, true, [&](const Word &word) {
                if (word.text != prefix) {
                    longer = true;
                    return false;
                }
                const bool japanese = language == VIME_JA;
                const auto right = japanese ? word.right() : 0;
                auto it = std::find_if(best[j].begin(), best[j].end(), [&](const Match &entry) {
                    return entry.right == right;
                });
                std::string piece_key;
                if (!reading && japanese && prefix.find("ー") != prefix.npos)
                    piece_key = keep_written_japanese_kana(prefix, word.key);
                for (const auto &prev : best[i]) {
                    auto cost = prev.cost + word.cost;
                    if (japanese) {
                        cost += dict.transition(prev.right, word.left());
                        if (j + 1 == offsets.size()) cost += dict.transition(right, 0);
                    }
                    if (it != best[j].end() && it->cost <= cost) continue;
                    auto keys = prev.keys;
                    if (reading && language == VIME_ZH && !keys.empty()) keys += ' ';
                    keys += !piece_key.empty() ? std::string_view(piece_key)
                                               : (reading ? word.reading : word.key);
                    if (it == best[j].end())
                        it = best[j].emplace(it, Match{cost, right, prev.words + 1, std::move(keys)});
                    else *it = Match{cost, right, prev.words + 1, std::move(keys)};
                }
                return true;
            });
            if (j == i + 1 && language == VIME_JA) {
                std::u32string cp;
                if (decode(prefix, cp) && cp.size() == 1 &&
                    ((cp[0] >= U'ぁ' && cp[0] <= U'ゖ') || (cp[0] >= U'ァ' && cp[0] <= U'ヶ') || cp[0] == U'ー')) {
                    const char32_t h = (cp[0] >= U'ァ' && cp[0] <= U'ヶ') ? char32_t(cp[0] - 0x60) : cp[0];
                    const std::string piece = encode(std::u32string_view(&h, 1));
                    auto it = std::find_if(best[j].begin(), best[j].end(), [](const Match &e) { return e.right == 0; });
                    for (const auto &prev : best[i]) {
                        const auto cost = prev.cost + 14000u + dict.transition(prev.right, 0);
                        if (it != best[j].end() && it->cost <= cost) continue;
                        if (it == best[j].end())
                            it = best[j].emplace(it, Match{cost, 0, prev.words + 1, prev.keys + piece});
                        else *it = Match{cost, 0, prev.words + 1, prev.keys + piece};
                    }
                }
            }
            if (!longer) break;
        }
    }
    if (best.back().empty()) return {};
    auto win = std::min_element(best.back().begin(), best.back().end(),
        [](const auto &a, const auto &b) { return a.cost < b.cost; });
    return {win->keys, win->cost, win->words};
}

std::string retype(const Dictionary &dict, uint32_t language, std::string_view text, bool reading) {
    return retype_scored(dict, language, text, reading).keys;
}

std::vector<Correction> fuzzy(const Dictionary &dict, std::string_view input, uint32_t options) {
    // Support up to two ambiguous initials or finals per word while verifying
    // syllable boundaries so internal letters (like the n in an) are not shifted.
    struct Pair { std::string_view a, b; uint32_t group; };
    static constexpr Pair pairs[] = {
        {"z", "zh", VIME_FUZZY_RETROFLEX}, {"s", "sh", VIME_FUZZY_RETROFLEX}, {"c", "ch", VIME_FUZZY_RETROFLEX},
        {"l", "n", VIME_FUZZY_INITIALS}, {"r", "l", VIME_FUZZY_INITIALS}, {"f", "h", VIME_FUZZY_INITIALS},
        {"an", "ang", VIME_FUZZY_NASAL}, {"en", "eng", VIME_FUZZY_NASAL}, {"in", "ing", VIME_FUZZY_NASAL}
    };
    struct Edit { size_t pos, to_size, boundary; };
    struct CandidateKey {
        std::string key;
        size_t next_start;
        Edit first;
    };
    std::vector<CandidateKey> first_edits;
    std::vector<std::string> seen;
    seen.emplace_back(input);
    for (const auto &pair : pairs) {
        if (!(options & (VIME_FUZZY | pair.group))) continue;
        for (auto from : {pair.a, pair.b}) {
            const auto to = from == pair.a ? pair.b : pair.a;
            for (size_t pos = 0; (pos = input.find(from, pos)) != input.npos; ++pos) {
                auto key = std::string(input).replace(pos, from.size(), to);
                if (std::find(seen.begin(), seen.end(), key) != seen.end()) continue;
                seen.push_back(key);
                const auto boundary = pair.group != VIME_FUZZY_NASAL ? pos : pos + to.size();
                first_edits.push_back({std::move(key), pos + to.size(), {pos, to.size(), boundary}});
                if (first_edits.size() >= 32) break;
            }
            if (first_edits.size() >= 32) break;
        }
        if (first_edits.size() >= 32) break;
    }
    auto accept_edits = [](const Word &word, std::initializer_list<Edit> edits) {
        for (const auto &e : edits) {
            if (e.boundary && e.boundary < word.key.size() &&
                !(word.breaks & (uint64_t{1} << (word.key.size() - e.boundary)))) return false;
            for (size_t j = e.pos + 1; j < e.pos + e.to_size; ++j)
                if (word.breaks & (uint64_t{1} << (word.key.size() - j))) return false;
        }
        return true;
    };
    std::vector<Correction> result;
    for (const auto &e1 : first_edits) {
        int count = 0;
        dict.lookup(VIME_ZH, e1.key, false, false, [&](const Word &word) {
            if (!accept_edits(word, {e1.first})) return true;
            result.push_back({word, 1800});
            return ++count < 8;
        });
        if (e1.key.size() < 4 || e1.next_start >= e1.key.size()) continue;
        for (const auto &pair : pairs) {
            if (!(options & (VIME_FUZZY | pair.group))) continue;
            for (auto from : {pair.a, pair.b}) {
                const auto to = from == pair.a ? pair.b : pair.a;
                for (size_t pos2 = e1.next_start; (pos2 = e1.key.find(from, pos2)) != e1.key.npos; ++pos2) {
                    auto key2 = e1.key;
                    key2.replace(pos2, from.size(), to);
                    if (std::find(seen.begin(), seen.end(), key2) != seen.end()) continue;
                    seen.push_back(key2);
                    const auto boundary2 = pair.group != VIME_FUZZY_NASAL ? pos2 : pos2 + to.size();
                    int c2 = 0;
                    dict.lookup(VIME_ZH, key2, false, false, [&](const Word &word) {
                        if (!accept_edits(word, {e1.first, {pos2, to.size(), boundary2}})) return true;
                        result.push_back({word, 2400});
                        return ++c2 < 4;
                    });
                }
            }
        }
    }
    return result;
}

std::string_view qwerty_neighbors(char key) {
    static const std::array<std::string, 26> table = [] {
        struct Pos { char ch; double x, y; };
        std::vector<Pos> coords;
        constexpr std::pair<std::string_view, double> rows[] = {
            {"qwertyuiop", 0.0}, {"asdfghjkl", 0.5}, {"zxcvbnm", 1.4}
        };
        for (size_t r = 0; r < 3; ++r) {
            auto [keys, inset] = rows[r];
            for (size_t c = 0; c < keys.size(); ++c)
                coords.push_back({keys[c], double(c) + inset, double(r)});
        }
        std::array<std::string, 26> out{};
        for (const auto &origin : coords) {
            std::vector<std::pair<double, char>> near;
            for (const auto &cand : coords) {
                if (cand.ch == origin.ch) continue;
                const double dist = std::hypot(cand.x - origin.x, cand.y - origin.y);
                if (dist > 0.0 && dist <= 1.25) near.emplace_back(dist, cand.ch);
            }
            std::sort(near.begin(), near.end(), [](const auto &a, const auto &b) {
                return std::abs(a.first - b.first) < 1e-9 ? a.second < b.second : a.first < b.first;
            });
            auto &dest = out[size_t(origin.ch - 'a')];
            for (auto [_, ch] : near) dest.push_back(ch);
        }
        return out;
    }();
    if (key < 'a' || key > 'z') return {};
    return table[size_t(key - 'a')];
}

std::vector<Correction> corrections(const Dictionary &dict, std::string_view input, bool allow_drop_last) {
    // Search one edit away only. Keep the original span even when the corrected
    // spelling has a different length. Exact candidates compete separately.
    std::vector<Correction> result;
    if (input.size() < 3 || input.size() > 14 || input.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != input.npos)
        return result;
    const std::string original(input);
    auto probe = [&](const std::string &key, uint32_t penalty) {
        if (key == input) return;
        int count = 0;
        dict.lookup(VIME_ZH, key, false, false, [&](const Word &word) {
            if (word.text.size() < 6) return true;
            result.push_back({word, penalty});
            return ++count < 3;
        });
    };
    for (size_t i = 0; i <= input.size(); ++i) {
        if (i < input.size()) {
            if (allow_drop_last || i + 1 < input.size())
                probe(std::string(original).erase(i, 1), 4200);
            if (i + 1 < input.size()) {
                auto key = original;
                std::swap(key[i], key[i + 1]);
                probe(key, 2000);
            }
            for (char adjacent : qwerty_neighbors(input[i])) {
                auto key = original;
                key[i] = adjacent;
                probe(key, 3200);
            }
        }
        for (char c = 'a'; c <= 'z'; ++c) probe(std::string(original).insert(i, 1, c), 3800);
    }
    return result;
}
} // namespace vime
