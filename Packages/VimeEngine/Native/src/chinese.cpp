#include "chinese.hpp"
#include "mandarin.hpp"

namespace vime {
bool chinese_layout(uint32_t language) {
    return language == VIME_ZH || (language >= VIME_NINE_KEY && language <= VIME_JYUTPING);
}

void lookup_mixed_initials(const Dictionary &dict, std::string_view keys, uint64_t required,
                           const Dictionary::Visitor &visit) {
    // Prefer a whole syllable to a shorter split. An explicit apostrophe is
    // a hard boundary, recorded from the right in the input key mask.
    constexpr size_t limit = 6;
    std::string_view parts[limit];
    char initials_key[limit];
    size_t count = 0;
    size_t full = 0, abbreviated = 0;
    const auto &valid = pinyin::mandarin_syllables();
    while (!keys.empty()) {
        if (count == limit) return;
        size_t width = 1;
        while (width < keys.size() && width < 6 && !(required & (uint64_t{1} << (keys.size() - width))))
            ++width;
        while (width > 1 && !valid.contains(keys.substr(0, width))) --width;
        if (width > 1) ++full;
        else if (!valid.contains(keys.substr(0, 1))) ++abbreviated;
        parts[count] = keys.substr(0, width);
        initials_key[count++] = keys.front();
        keys.remove_prefix(width);
    }
    if (!full || !abbreviated) return;
    // Bound work for common two-letter codes. Verify every full syllable:
    // the initials alone would also match unrelated readings.
    unsigned scanned = 0;
    dict.lookup(initials, {initials_key, count}, false, false, [&](const Word &word) {
        if (++scanned > 128) return false;
        auto reading = word.reading;
        for (size_t i = 0; i < count; ++i) {
            const auto end = reading.find(' ');
            if ((end == reading.npos) != (i + 1 == count)) return true;
            const auto part = parts[i];
            if (!reading.starts_with(part)) return true;
            if ((part.size() > 1 || valid.contains(part)) && reading.substr(0, end) != part) return true;
            if (end != reading.npos) reading.remove_prefix(end + 1);
        }
        // Two or more fully typed syllables identify a phrase more reliably
        // than a new split into a short word and a two-letter abbreviation.
        auto match = word;
        match.cost += full >= 2 && abbreviated == 1 ? 1000 : 4000;
        return visit(match);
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
    auto result = replace_longest(dict, text, s2t);
    if (script == VIME_TAIWAN)
        return replace_longest(dict, replace_longest(dict, result, tw), twvar);
    if (script == VIME_HONG_KONG) return replace_longest(dict, result, hk);
    return result;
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
                for (const auto &prev : best[i]) {
                    auto cost = prev.cost + word.cost;
                    if (japanese) {
                        cost += dict.transition(prev.right, word.left());
                        if (j + 1 == offsets.size()) cost += dict.transition(right, 0);
                    }
                    if (it != best[j].end() && it->cost <= cost) continue;
                    auto keys = prev.keys;
                    if (reading && language == VIME_ZH && !keys.empty()) keys += ' ';
                    keys += reading ? word.reading : word.key;
                    if (it == best[j].end())
                        it = best[j].emplace(it, Match{cost, right, prev.words + 1, std::move(keys)});
                    else *it = Match{cost, right, prev.words + 1, std::move(keys)};
                }
                return true;
            });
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
    // One ambiguous initial or final per word. Verify the actual syllable
    // boundary on the dictionary side, e.g. don't treat the n in an as l.
    struct Pair { std::string_view a, b; uint32_t group; };
    static constexpr Pair pairs[] = {
        {"z", "zh", VIME_FUZZY_RETROFLEX}, {"s", "sh", VIME_FUZZY_RETROFLEX}, {"c", "ch", VIME_FUZZY_RETROFLEX},
        {"l", "n", VIME_FUZZY_INITIALS}, {"f", "h", VIME_FUZZY_INITIALS},
        {"an", "ang", VIME_FUZZY_NASAL}, {"en", "eng", VIME_FUZZY_NASAL}, {"in", "ing", VIME_FUZZY_NASAL}
    };
    std::vector<Correction> result;
    for (const auto &pair : pairs) {
        if (!(options & (VIME_FUZZY | pair.group))) continue;
        for (auto from : {pair.a, pair.b}) {
            const auto to = from == pair.a ? pair.b : pair.a;
            for (size_t pos = 0; (pos = input.find(from, pos)) != input.npos; ++pos) {
                auto key = std::string(input).replace(pos, from.size(), to);
                const auto boundary = pair.group != VIME_FUZZY_NASAL ? pos : pos + to.size();
                int count = 0;
                dict.lookup(VIME_ZH, key, false, false, [&](const Word &word) {
                    if (boundary && boundary < key.size() &&
                        !(word.breaks & (uint64_t{1} << (key.size() - boundary)))) return true;
                    for (size_t j = pos + 1; j < pos + to.size(); ++j)
                        if (word.breaks & (uint64_t{1} << (key.size() - j))) return true;
                    result.push_back({word, 1800});
                    return ++count < 8;
                });
            }
        }
    }
    return result;
}

std::vector<Correction> corrections(const Dictionary &dict, std::string_view input) {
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
            result.push_back({word, penalty});
            return ++count < 3;
        });
    };
    static constexpr std::string_view rows[]{"qwertyuiop", "asdfghjkl", "zxcvbnm"};
    for (size_t i = 0; i <= input.size(); ++i) {
        if (i < input.size()) {
            probe(std::string(original).erase(i, 1), 4200);
            if (i + 1 < input.size()) {
                auto key = original;
                std::swap(key[i], key[i + 1]);
                probe(key, 2000);
            }
            for (auto row : rows) {
                const auto pos = row.find(input[i]);
                if (pos == row.npos) continue;
                for (auto adjacent : {pos - 1, pos + 1}) {
                    if (adjacent >= row.size()) continue;
                    auto key = original;
                    key[i] = row[adjacent];
                    probe(key, 3200);
                }
            }
        }
        for (char c = 'a'; c <= 'z'; ++c) probe(std::string(original).insert(i, 1, c), 3800);
    }
    return result;
}
} // namespace vime
