#include "chinese.hpp"
#include "mandarin.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <deque>
#include <map>
#include <unordered_map>

namespace vime {
bool chinese_layout(uint32_t language) {
    return language == VIME_ZH || (language >= VIME_NINE_KEY && language <= VIME_JYUTPING);
}

void lookup_mixed_initials(const Dictionary &dict, std::string_view keys, uint64_t required,
                           const Dictionary::Visitor &visit, std::span<uint64_t> absent) {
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
        if (auto canon = canonical_mandarin_syllable(p); !canon.empty()) return canon;
        std::string s(p);
        if (s.size() >= 2 && (s[0] == 'j' || s[0] == 'q' || s[0] == 'x' || s[0] == 'y') && s[1] == 'v')
            s[1] = 'u';
        else if (s == "lue") s = "lve";
        else if (s == "nue") s = "nve";
        return s;
    };
    // Index the same complete syllables and proper prefixes once, including
    // spellings normalized before the original longest-match check.
    struct Node { uint16_t next[26]{}; bool full = false, opening = false; };
    static const auto trie = [&] {
        std::unordered_set<std::string_view> openings;
        for (auto syl : valid)
            for (size_t n = 1; n < syl.size(); ++n) openings.insert(syl.substr(0, n));
        std::vector<Node> nodes(1);
        auto insert = [&](std::string_view spelling) {
            size_t at = 0;
            for (size_t n = 0; n < spelling.size(); ++n) {
                const auto letter = spelling[n] - 'a';
                if (!nodes[at].next[letter]) {
                    nodes[at].next[letter] = uint16_t(nodes.size());
                    nodes.emplace_back();
                }
                at = nodes[at].next[letter];
                const auto part = norm_part(spelling.substr(0, n + 1));
                nodes[at].full = valid.contains(part);
                nodes[at].opening = openings.contains(part);
            }
        };
        for (auto syl : valid) {
            insert(syl);
            if (syl.size() >= 2 && syl[1] == 'u' && std::string_view("jqxy").find(syl[0]) != syl.npos) {
                std::string alt(syl);
                alt[1] = 'v';
                insert(alt);
            }
        }
        return nodes;
    }();
    while (!keys.empty()) {
        if (count == limit) return;
        size_t at = 0, width = 1, pref = 1;
        for (size_t n = 0; n < keys.size() && n < 6; ++n) {
            if (n && (required & (uint64_t{1} << (keys.size() - n)))) break;
            const unsigned letter = keys[n] - 'a';
            if (letter >= 26) break;
            at = trie[at].next[letter];
            if (!at) break;
            if (trie[at].full) width = n + 1;
            if (trie[at].opening && n < 5) pref = n + 1;
        }
        if (width > 1) {
            ++full;
        } else {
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
    std::array<std::string, limit> normalized;
    std::array<bool, limit> complete;
    auto prepare = [&] {
        for (size_t i = 0; i < count; ++i) {
            normalized[i] = norm_part(parts[i]);
            complete[i] = valid.contains(normalized[i]);
        }
    };
    bool prepared = false;
    auto check_word = [&](const Word &word, unsigned cap) -> bool {
        if (!prepared) { prepare(); prepared = true; }
        if (++scanned > cap) return false;
        auto reading = word.reading;
        for (size_t i = 0; i < count; ++i) {
            const auto end = reading.find(' ');
            if ((end == reading.npos) != (i + 1 == count)) return true;
            const auto &part = normalized[i];
            const auto syl = reading.substr(0, end);
            if (!syl.starts_with(part)) return true;
            if (part.size() > 1 && complete[i] && syl != part) return true;
            if (part.size() == 1 && (part[0] == 'z' || part[0] == 'c' || part[0] == 's') &&
                !complete[i] && syl.size() > 1 && syl[1] == 'h' && !full)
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
    }
    auto lookup = [&] {
        scanned = 0;
        // Many spellings collapse to the same initials. Only cache proven
        // dictionary misses, never a mismatch against this particular split.
        uint64_t code = 0;
        uint64_t *slot = nullptr;
        if (!absent.empty()) {
            for (size_t i = 0; i < count; ++i) code = (code << 8) | uint8_t(initials_key[i]);
            slot = &absent[std::hash<std::string_view>{}({initials_key, count}) % absent.size()];
            if (*slot == code) return;
        }
        dict.lookup(initials, {initials_key, count}, false, false, [&](const Word &word) {
            return check_word(word, 2048);
        });
        if (slot && !scanned) *slot = code;
    };
    lookup();

    // The longest split can absorb the next initial (huan-g-d-f becomes
    // huang-d-f) or join two initials (zhu-y-a-q becomes zhu-ya-q).
    // Keep the verified word for each complete opening plus initials.
    const size_t greedy = parts[0].size();
    const bool single_tail = count == 1 + original_keys.size() - greedy;
    for (size_t n = 2; n <= greedy && n + 1 < original_keys.size(); ++n) {
        const auto rest = original_keys.substr(n);
        if ((n == greedy && single_tail) || rest.size() >= limit ||
            rest.find_first_of("iuv") != rest.npos || !valid.contains(original_keys.substr(0, n))) continue;
        parts[0] = original_keys.substr(0, n);
        count = 1;
        for (size_t i = 0; i < rest.size(); ++i) {
            parts[count] = rest.substr(i, 1);
            initials_key[count++] = rest[i];
        }
        full = 1;
        abbreviated = rest.size();
        prepared = false;
        lookup();
    }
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

std::string canonical_mandarin_syllable(std::string_view input) {
    if (input.empty() || input.size() > 8) return {};
    std::string s(input);
    if (s.size() >= 2 && (s[0] == 'j' || s[0] == 'q' || s[0] == 'x' || s[0] == 'y') && s[1] == 'v')
        s[1] = 'u';
    else if (s == "lue") s = "lve";
    else if (s == "nue") s = "nve";

    const auto &canonicals = pinyin::mandarin_syllables();
    if (s.size() >= 4 && s.ends_with("uei")) {
        std::string alt = s.substr(0, s.size() - 3) + "ui";
        if (canonicals.contains(alt)) return alt;
    } else if (s.size() >= 4 && s.ends_with("iou")) {
        std::string alt = s.substr(0, s.size() - 3) + "iu";
        if (canonicals.contains(alt)) return alt;
    } else if (s.size() >= 4 && s.ends_with("uen") &&
               s[0] != 'j' && s[0] != 'q' && s[0] != 'x' && s[0] != 'y') {
        std::string alt = s.substr(0, s.size() - 3) + "un";
        if (canonicals.contains(alt)) return alt;
    }
    if (canonicals.contains(s)) return s;
    return {};
}

bool is_valid_mandarin_spelling(std::string_view input) {
    return pinyin::mandarin_input_syllables().contains(input);
}

std::span<const SyllableTypo> lookup_syllable_typo(std::string_view key) {
    if (key.size() < 3 || key.size() > 7) return {};
    if (key[0] == 'i' || key[0] == 'u' || key[0] == 'v') return {};

    struct TypoIndex {
        std::deque<std::string> keys;
        std::vector<SyllableTypo> entries;
        std::unordered_map<std::string_view, std::pair<size_t, size_t>> by_key;
    };

    static const TypoIndex index = [] {
        auto row_neighbors = [](char ch, char out[2], size_t &n) {
            n = 0;
            static constexpr std::string_view rows[] = {"qwertyuiop", "asdfghjkl", "zxcvbnm"};
            for (auto row : rows) {
                auto pos = row.find(ch);
                if (pos == row.npos) continue;
                if (pos > 0) out[n++] = row[pos - 1];
                if (pos + 1 < row.size()) out[n++] = row[pos + 1];
                return;
            }
        };
        std::map<std::string, std::vector<SyllableTypo>> built;
        auto add = [&](std::string cand, std::string_view syl, uint8_t tier) {
            if (cand.size() < 3 || cand.size() > 7) return;
            if (cand[0] == 'i' || cand[0] == 'u' || cand[0] == 'v') return;
            const bool has_vowel = std::any_of(cand.begin(), cand.end(), [](char c) {
                return c == 'a' || c == 'e' || c == 'i' || c == 'o' || c == 'u';
            });
            if (!has_vowel && cand != "zhng" && cand != "chng" && cand != "shng") return;
            if (is_valid_mandarin_spelling(cand)) return;
            auto &vec = built[std::move(cand)];
            auto it = std::find_if(vec.begin(), vec.end(),
                                   [&](const SyllableTypo &t) { return t.canonical == syl; });
            if (it == vec.end()) vec.push_back({syl, tier});
            else it->tier = std::min(it->tier, tier);
        };

        for (std::string_view syl : pinyin::mandarin_syllables()) {
            // Tier 1: adjacent letter swap and 1D same-row substitution.
            for (size_t i = 0; i + 1 < syl.size(); ++i) {
                if (syl[i] == syl[i + 1]) continue;
                std::string cand(syl);
                std::swap(cand[i], cand[i + 1]);
                add(std::move(cand), syl, 1);
            }
            for (size_t i = 0; i < syl.size(); ++i) {
                char nb[2];
                size_t n = 0;
                row_neighbors(syl[i], nb, n);
                for (size_t j = 0; j < n; ++j) {
                    std::string cand(syl);
                    cand[i] = nb[j];
                    add(std::move(cand), syl, 1);
                }
            }
            // Tier 2: dropped letter, doubled letter, and 1D fat-finger insertion pair.
            for (size_t i = 0; i < syl.size(); ++i) {
                std::string dropped(syl);
                dropped.erase(i, 1);
                add(std::move(dropped), syl, 2);

                std::string doubled(syl);
                doubled.insert(i, 1, syl[i]);
                add(std::move(doubled), syl, 2);

                char nb[2];
                size_t n = 0;
                row_neighbors(syl[i], nb, n);
                for (size_t j = 0; j < n; ++j) {
                    std::string after(syl);
                    after.insert(i + 1, 1, nb[j]);
                    add(std::move(after), syl, 2);

                    std::string before(syl);
                    before.insert(i, 1, nb[j]);
                    add(std::move(before), syl, 2);
                }
            }
        }

        TypoIndex out;
        out.by_key.reserve(built.size());
        for (auto &[k, vec] : built) {
            std::sort(vec.begin(), vec.end(), [](const SyllableTypo &a, const SyllableTypo &b) {
                return std::tie(a.tier, a.canonical) < std::tie(b.tier, b.canonical);
            });
            out.keys.push_back(k);
            const size_t offset = out.entries.size();
            const size_t count = vec.size();
            out.entries.insert(out.entries.end(), vec.begin(), vec.end());
            out.by_key.emplace(std::string_view(out.keys.back()), std::pair{offset, count});
        }
        return out;
    }();

    auto it = index.by_key.find(key);
    if (it == index.by_key.end()) return {};
    return {index.entries.data() + it->second.first, it->second.second};
}

std::vector<FuzzySyllable> mandarin_syllable_fuzzy(std::string_view canonical, uint32_t options) {
    std::vector<FuzzySyllable> out;
    if (!(options & fuzzy_mask) || canonical.empty()) return out;
    const auto &canonicals = pinyin::mandarin_syllables();
    auto push_if_valid = [&](const std::string &cand, uint32_t penalty) {
        if (cand == canonical) return;
        auto it = canonicals.find(cand);
        if (it == canonicals.end()) return;
        auto prev = std::find_if(out.begin(), out.end(),
                                 [&](const FuzzySyllable &f) { return f.syllable == *it; });
        if (prev == out.end()) out.push_back({*it, penalty});
        else prev->penalty = std::min(prev->penalty, penalty);
    };

    std::vector<std::string> initials_step;
    auto try_replace_prefix = [&](std::string_view s, std::string_view from, std::string_view to) {
        if (s.starts_with(from)) {
            std::string cand = std::string(to) + std::string(s.substr(from.size()));
            push_if_valid(cand, 1800);
            initials_step.push_back(std::move(cand));
        }
    };
    if (options & (VIME_FUZZY | VIME_FUZZY_RETROFLEX)) {
        if (canonical.starts_with("zh")) try_replace_prefix(canonical, "zh", "z");
        else if (canonical.starts_with("z")) try_replace_prefix(canonical, "z", "zh");
        if (canonical.starts_with("sh")) try_replace_prefix(canonical, "sh", "s");
        else if (canonical.starts_with("s")) try_replace_prefix(canonical, "s", "sh");
        if (canonical.starts_with("ch")) try_replace_prefix(canonical, "ch", "c");
        else if (canonical.starts_with("c")) try_replace_prefix(canonical, "c", "ch");
    }
    if (options & (VIME_FUZZY | VIME_FUZZY_INITIALS)) {
        try_replace_prefix(canonical, "l", "n");
        try_replace_prefix(canonical, "n", "l");
        try_replace_prefix(canonical, "r", "l");
        try_replace_prefix(canonical, "l", "r");
        try_replace_prefix(canonical, "f", "h");
        try_replace_prefix(canonical, "h", "f");
    }
    if (options & (VIME_FUZZY | VIME_FUZZY_NASAL)) {
        auto apply_nasal = [&](std::string_view base, uint32_t penalty) {
            static constexpr std::pair<std::string_view, std::string_view> nasals[] = {
                {"ang", "an"}, {"an", "ang"}, {"eng", "en"}, {"en", "eng"}, {"ing", "in"}, {"in", "ing"}
            };
            for (auto [from, to] : nasals) {
                if (base.ends_with(from)) {
                    push_if_valid(std::string(base.substr(0, base.size() - from.size())) + std::string(to), penalty);
                    break;
                }
            }
        };
        apply_nasal(canonical, 1800);
        for (const auto &mid : initials_step) apply_nasal(mid, 2400);
    }
    return out;
}
} // namespace vime
