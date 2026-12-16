#include "korean.hpp"
#include "english.hpp"
#include <optional>

namespace vime {
namespace {
using namespace std::literals;
constexpr auto onsets = U"ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ"sv;
constexpr auto vowels = U"ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ"sv;
constexpr auto tails = U" ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ"sv;
constexpr std::u32string_view groups[]{U"ㄱㅋㄲ", U"ㄴㄹ", U"ㄷㅌㄸ", U"ㅂㅍㅃ",
                                       U"ㅅㅎㅆ", U"ㅈㅊㅉ", U"ㅇㅁ"};
constexpr std::u32string_view strokes[]{
    U"ㅣㆍ", U"ㅣㆍㅣ", U"ㅣㆍㆍ", U"ㅣㆍㆍㅣ", U"ㆍㅣ", U"ㆍㅣㅣ", U"ㆍㆍㅣ", U"ㆍㆍㅣㅣ",
    U"ㆍㅡ", U"ㆍㅡㅣㆍ", U"ㆍㅡㅣㆍㅣ", U"ㆍㅡㅣ", U"ㆍㆍㅡ", U"ㅡㆍ", U"ㅡㆍㆍㅣ", U"ㅡㆍㆍㅣㅣ",
    U"ㅡㆍㅣ", U"ㅡㆍㆍ", U"ㅡ", U"ㅡㅣ", U"ㅣ"
};
struct Join { char32_t a, b, joined; };
constexpr Join compounds[]{
    {U'ㅗ',U'ㅏ',U'ㅘ'}, {U'ㅗ',U'ㅐ',U'ㅙ'}, {U'ㅗ',U'ㅣ',U'ㅚ'},
    {U'ㅜ',U'ㅓ',U'ㅝ'}, {U'ㅜ',U'ㅔ',U'ㅞ'}, {U'ㅜ',U'ㅣ',U'ㅟ'}, {U'ㅡ',U'ㅣ',U'ㅢ'},
    {U'ㄱ',U'ㅅ',U'ㄳ'}, {U'ㄴ',U'ㅈ',U'ㄵ'}, {U'ㄴ',U'ㅎ',U'ㄶ'},
    {U'ㄹ',U'ㄱ',U'ㄺ'}, {U'ㄹ',U'ㅁ',U'ㄻ'}, {U'ㄹ',U'ㅂ',U'ㄼ'}, {U'ㄹ',U'ㅅ',U'ㄽ'},
    {U'ㄹ',U'ㅌ',U'ㄾ'}, {U'ㄹ',U'ㅍ',U'ㄿ'}, {U'ㄹ',U'ㅎ',U'ㅀ'}, {U'ㅂ',U'ㅅ',U'ㅄ'}
};
char32_t combine(char32_t a, char32_t b) {
    for (auto rule : compounds) if (rule.a == a && rule.b == b) return rule.joined;
    return 0;
}
std::u32string_view group(char32_t key) {
    for (auto item : groups) if (item.front() == key) return item;
    return {};
}

void spell(std::u32string &word, char32_t key) {
    const auto vowel = vowels.find(key);
    const auto last = word.empty() ? U' ' : word.back();
    if (last >= U'가' && last <= U'힣') {
        const auto tail = (last - U'가') % 28;
        if (vowel != vowels.npos) {
            if (tail) {
                // A vowel moves the last consonant of a coda to the next onset.
                char32_t onset = tails[tail], rest = U' ';
                for (auto rule : compounds)
                    if (rule.joined == onset) { rest = rule.a; onset = rule.b; break; }
                word.back() = char32_t(last - tail + tails.find(rest));
                word += char32_t(U'가' + (onsets.find(onset) * 21 + vowel) * 28);
                return;
            }
            const auto old = (last - U'가') / 28 % 21;
            if (auto joint = combine(vowels[old], key)) {
                word.back() = char32_t(last - old * 28 + vowels.find(joint) * 28);
                return;
            }
        } else {
            auto coda = tail ? combine(tails[tail], key) : key;
            if (coda && tails.find(coda) != tails.npos) {
                word.back() = char32_t(last - tail + tails.find(coda));
                return;
            }
        }
    } else if (vowel != vowels.npos) {
        if (onsets.find(last) != onsets.npos) {
            word.back() = char32_t(U'가' + (onsets.find(last) * 21 + vowel) * 28);
            return;
        }
        if (auto joint = combine(last, key)) {
            word.back() = joint;
            return;
        }
    }
    word += key;
}

std::u32string from_pad(const std::vector<Hangul::Stroke> &events) {
    std::u32string output, run;
    auto flush = [&](bool last) {
        auto rest = std::u32string_view(run);
        while (!rest.empty()) {
            size_t dots = 0;
            while (dots < rest.size() && rest[dots] == U'ㆍ') ++dots;
            if (dots >= 3) rest.remove_prefix(dots - (dots % 2 ? 1 : 2));
            size_t best = 0, length = 0;
            for (size_t i = 0; i < std::size(strokes); ++i) {
                if (strokes[i].size() > length && rest.starts_with(strokes[i])) {
                    best = i;
                    length = strokes[i].size();
                }
            }
            if (length) output += vowels[best];
            else if (last && rest.find_first_not_of(U'ㆍ') == rest.npos) {
                output += rest.size() == 1 ? U'ㆍ' : U'ᆢ';
                break;
            }
            rest.remove_prefix(length ? length : 1);
        }
        run.clear();
    };
    for (const auto &event : events) {
        auto consonants = group(event.key);
        if (consonants.empty()) run += event.key;
        else {
            flush(false);
            output += consonants[(event.taps - 1) % consonants.size()];
        }
    }
    flush(true);
    return output;
}

std::u32string expanded(std::u32string_view input) {
    std::u32string output;
    for (auto c : input) {
        auto it = std::find_if(std::begin(compounds), std::end(compounds),
                               [c](const auto &item) { return item.joined == c; });
        if (it == std::end(compounds)) output += c;
        else { output += it->a; output += it->b; }
    }
    return output;
}
std::u32string decompose(std::u32string_view text) {
    std::u32string letters;
    for (auto c : text) {
        if (c >= U'가' && c <= U'힣') {
            const auto id = c - U'가';
            letters += onsets[id / 588];
            letters += vowels[id / 28 % 21];
            if (id % 28) letters += tails[id % 28];
        } else letters += c;
    }
    return expanded(letters);
}
} // namespace

void Hangul::erase(bool pad) {
    cycling = false;
    if (pad) {
        strokes.pop_back();
        return;
    }
    if (active) {
        auto letters = decompose(std::u32string_view(syllables).substr(syllables.size() - 1));
        letters.pop_back();
        std::u32string last;
        for (auto c : letters) spell(last, c);
        active = !last.empty();
        if (active) syllables.back() = last.back();
        else syllables.pop_back();
    } else {
        syllables.pop_back();
    }
    // A final consonant may have moved to a new syllable before this
    // deletion. Never replay it back into the already committed syllable.
    if (!active) {
        strokes.resize(starts.back());
        starts.pop_back();
    } else if (!strokes.empty()) {
        auto &key = strokes.back().key;
        for (auto rule : compounds) if (rule.joined == key) { key = rule.a; return; }
        strokes.pop_back();
    } else strokes.clear();
}

uint32_t Hangul::count() const {
    uint32_t n = 0;
    for (const auto &stroke : strokes) n += stroke.taps;
    return n;
}

bool Hangul::append(char32_t key, bool pad, uint32_t elapsed) {
    if (pad) {
        const bool consonant = !group(key).empty();
        if (!consonant && std::u32string_view(U"ㅣㆍㅡ").find(key) == std::u32string_view::npos) return false;
        if (consonant && cycling && elapsed < 1000 && !strokes.empty() && strokes.back().key == key)
            ++strokes.back().taps;
        else strokes.push_back({key, 1});
        cycling = consonant;
    } else {
        if (key >= 0x1100 && key <= 0x1112) key = onsets[key - 0x1100];
        if (key >= 0x1161 && key <= 0x1175) key = vowels[key - 0x1161];
        if (key >= 0x11a8 && key <= 0x11c2) key = tails[key - 0x11a7];
        if (!is_key(VIME_KOREAN, key)) return false;
        const auto old_size = syllables.size();
        const auto old_last = old_size ? syllables.back() : 0;
        if (active) spell(syllables, key);
        else syllables += key;
        if (syllables.size() > old_size) {
            const bool moved = old_size && syllables[old_size - 1] != old_last;
            starts.push_back(strokes.size() - size_t(moved));
        }
        active = true;
        strokes.push_back({key, 1});
    }
    return true;
}

std::string Hangul::to_english_letters(std::u32string_view jamos) {
    std::string out;
    out.reserve(jamos.size());
    for (char32_t raw : expanded(jamos)) {
        auto pos = korean_plain.find(raw);
        if (pos == korean_plain.npos) pos = korean_shift.find(raw);
        if (pos == korean_shift.npos) return {};
        out += qwerty[pos];
    }
    return out;
}

namespace {
std::span<const std::string_view> particles_for(char32_t last) {
    static constexpr std::string_view no_batchim[] = {
        "는", "가", "를", "에", "에서", "로", "도", "의", "와", "만", "부터", "까지", "처럼", "보다", "한테"
    };
    static constexpr std::string_view with_batchim[] = {
        "은", "이", "을", "에", "에서", "으로", "도", "의", "과", "만", "부터", "까지", "처럼", "보다", "한테"
    };
    static constexpr std::string_view rieul_batchim[] = {
        "은", "이", "을", "에", "에서", "로", "도", "의", "과", "만", "부터", "까지", "처럼", "보다", "한테"
    };
    if (last < U'가' || last > U'힣') return {};
    const auto tail = (last - U'가') % 28;
    if (!tail) return no_batchim;
    if (tails[tail] == U'ㄹ') return rieul_batchim;
    return with_batchim;
}

const std::vector<std::pair<char32_t, std::vector<char32_t>>> &keyboard_neighbors() {
    static const auto table = [] {
        constexpr std::string_view rows_plain[] = {"ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔ", "ㅁㄴㅇㄹㅎㅗㅓㅏㅣ", "ㅋㅌㅊㅍㅠㅜㅡ"};
        // Manually indexed from KS X 5002 to avoid UTF-32 string literals with offsets.
        struct KeySpec { char32_t plain; char32_t shifted; float x; float y; };
        constexpr float row_offsets[] = {0.0f, 0.5f, 1.5f};
        constexpr std::u32string_view plain_rows[] = {U"ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔ", U"ㅁㄴㅇㄹㅎㅗㅓㅏㅣ", U"ㅋㅌㅊㅍㅠㅜㅡ"};
        constexpr std::u32string_view shift_rows[] = {U"ㅃㅉㄸㄲㅆㅛㅕㅑㅒㅖ", U"ㅁㄴㅇㄹㅎㅗㅓㅏㅣ", U"ㅋㅌㅊㅍㅠㅜㅡ"};
        std::vector<KeySpec> specs;
        for (size_t r = 0; r < 3; ++r) {
            for (size_t c = 0; c < plain_rows[r].size(); ++c) {
                specs.push_back({plain_rows[r][c], shift_rows[r][c], float(c) + row_offsets[r], float(r)});
            }
        }
        (void)rows_plain;
        std::vector<std::pair<char32_t, float>> coords_keys;
        std::vector<std::pair<float, float>> coords;
        for (const auto &s : specs) {
            coords_keys.push_back({s.plain, s.x});
            coords.push_back({s.x, s.y});
            if (s.shifted != s.plain) {
                coords_keys.push_back({s.shifted, s.x});
                coords.push_back({s.x, s.y});
            }
        }
        std::vector<std::pair<char32_t, std::vector<char32_t>>> map;
        for (size_t i = 0; i < coords_keys.size(); ++i) {
            std::vector<char32_t> adj;
            for (size_t j = 0; j < coords_keys.size(); ++j) {
                if (coords_keys[i].first == coords_keys[j].first) continue;
                const float dx = coords[i].first - coords[j].first;
                const float dy = coords[i].second - coords[j].second;
                if (dx * dx + dy * dy <= 1.25f * 1.25f + 1e-5f) adj.push_back(coords_keys[j].first);
            }
            map.emplace_back(coords_keys[i].first, std::move(adj));
        }
        return map;
    }();
    return table;
}
} // namespace

std::vector<Suggestion> Hangul::compose(const Dictionary &dict, bool pad, bool allow_english) {
    auto jamo = pad ? from_pad(strokes) : decompose(syllables);
    auto word = syllables;
    if (pad) for (auto c : jamo) spell(word, c);
    display = encode(word);
    if (display.empty()) return {};
    std::vector<Suggestion> results;
    auto keys = expanded(jamo);
    auto reading = encode(keys);
    auto add = [&](std::string_view text, uint32_t cost, uint32_t flags) {
        if (text.empty() || text == display) return;
        auto same = std::find_if(results.begin(), results.end(), [&](const auto &r) { return r.text == text; });
        if (same != results.end()) {
            if (same->cost <= cost) return;
            results.erase(same);
        }
        auto pos = std::lower_bound(results.begin(), results.end(), cost,
                                    [](const auto &r, uint32_t n) { return r.cost < n; });
        results.insert(pos, {std::string(text), reading, cost, flags});
        if (results.size() > 16) results.pop_back();
    };

    bool korean_match = false;
    bool exact_known = false;
    bool has_prefix = false;
    bool valid_noun_particle = false;
    if (keys.size() >= 1) {
        dict.lookup(VIME_KOREAN, reading, false, true, [&](const Word &w) {
            korean_match = true;
            if (w.key == reading) {
                if (w.cost <= 13500) exact_known = true;
            } else {
                has_prefix = true;
            }
            add(w.text, w.cost, VIME_COMPLETION);
            return true;
        });
    }
    if (keys.size() >= 2) {

        size_t pcount = 0;
        dict.lookup(ko_noun, reading, false, false, [&](const Word &) {
            auto particles = particles_for(word.back());
            for (size_t i = 0; i < particles.size() && pcount < 6; ++i, ++pcount)
                add(display + std::string(particles[i]), 8200u + uint32_t(i) * 100u, VIME_PARTICLE);
            return false;
        });

        // Stem + partial/complete particle (e.g. 학교 + ㅇㅔㅅ -> 학교에서, 학굥 -> 학교에).
        if (!word.empty() && word.size() <= 16) {
            std::vector<std::u32string> candidate_stems;
            if (word.size() >= 2) {
                const size_t min_stem = word.size() > 2 ? word.size() - 2 : 1;
                for (size_t len = word.size() - 1; len >= min_stem; --len)
                    candidate_stems.emplace_back(word.substr(0, len));
            }
            if (word.back() >= U'가' && word.back() <= U'힣' && (word.back() - U'가') % 28 != 0) {
                auto stripped = word;
                const auto tail = (stripped.back() - U'가') % 28;
                stripped.back() = char32_t(stripped.back() - tail);
                candidate_stems.push_back(std::move(stripped));
            }
            for (const auto &stem_u32 : candidate_stems) {
                const auto stem_jamo = decompose(stem_u32);
                if (stem_jamo.size() >= keys.size() ||
                    std::u32string_view(keys).substr(0, stem_jamo.size()) != stem_jamo)
                    continue;
                const auto stem_reading = encode(stem_jamo);
                bool is_noun = false;
                dict.lookup(ko_noun, stem_reading, false, false, [&](const Word &) {
                    is_noun = true;
                    return false;
                });
                if (!is_noun) continue;
                const auto stem_utf8 = encode(stem_u32);
                const auto tail_jamo = std::u32string_view(keys).substr(stem_jamo.size());
                auto particles = particles_for(stem_u32.back());
                for (size_t i = 0; i < particles.size() && pcount < 6; ++i) {
                    std::u32string p_u32;
                    if (!decode(particles[i], p_u32)) continue;
                    const auto p_jamo = decompose(p_u32);
                    if (p_jamo == tail_jamo) valid_noun_particle = true;
                    if (!p_jamo.starts_with(tail_jamo)) continue;
                    korean_match = true;
                    if (stem_utf8 + std::string(particles[i]) != display) {
                        add(stem_utf8 + std::string(particles[i]), 8100u + uint32_t(i) * 100u, VIME_PARTICLE);
                        ++pcount;
                    }
                }
            }
        }
    }

    const bool has_standalone_jamo = std::any_of(word.begin(), word.end(), [](char32_t c) {
        return c < U'가' || c > U'힣';
    });
    if (!pad && keys.size() >= 3 && keys.size() <= 16 &&
        !exact_known && !valid_noun_particle && !(has_prefix && !has_standalone_jamo)) {
        struct Correction { uint32_t op_cost, dict_cost; std::string text; };
        std::vector<Correction> found;
        auto consider = [&](const std::u32string &cand, uint32_t op_cost) {
            if (cand == keys) return;
            dict.lookup(VIME_KOREAN, encode(cand), false, false, [&](const Word &w) {
                if (w.cost > 12500 || w.text == display) return true;
                auto it = std::find_if(found.begin(), found.end(), [&](const Correction &c) {
                    return c.text == w.text;
                });
                if (it != found.end()) {
                    if (std::tie(op_cost, w.cost) < std::tie(it->op_cost, it->dict_cost)) {
                        it->op_cost = op_cost;
                        it->dict_cost = w.cost;
                    }
                } else {
                    found.push_back({op_cost, w.cost, std::string(w.text)});
                }
                return true;
            });
        };
        for (size_t i = 0; i + 1 < keys.size(); ++i) {
            if (keys[i] == keys[i + 1]) continue;
            auto copy = keys;
            std::swap(copy[i], copy[i + 1]);
            consider(copy, 1);
        }
        const auto &neighbors = keyboard_neighbors();
        for (size_t i = 0; i < keys.size(); ++i) {
            auto it = std::find_if(neighbors.begin(), neighbors.end(), [&](const auto &item) {
                return item.first == keys[i];
            });
            if (it == neighbors.end()) continue;
            auto copy = keys;
            for (char32_t nb : it->second) {
                copy[i] = nb;
                consider(copy, 1);
            }
        }
        if (keys.size() >= 4) {
            for (size_t i = 0; i < keys.size(); ++i) {
                auto copy = keys;
                copy.erase(i, 1);
                consider(copy, 2);
            }
        }
        if (found.size() < 3) {
            static constexpr std::u32string_view omitted = U"ㅏㅓㅗㅜㅡㅣㅐㅔㅇㄴㄹㄱㅅㄷㅁㅂㅈㅎ";
            for (size_t i = 0; i <= keys.size(); ++i) {
                for (char32_t j : omitted) {
                    auto copy = keys;
                    copy.insert(i, 1, j);
                    consider(copy, 2);
                }
            }
        }
        std::sort(found.begin(), found.end(), [](const Correction &a, const Correction &b) {
            return std::tie(a.op_cost, a.dict_cost, a.text) < std::tie(b.op_cost, b.dict_cost, b.text);
        });
        for (size_t i = 0; i < std::min<size_t>(3, found.size()); ++i)
            add(found[i].text, 2700u + found[i].op_cost * 300u + found[i].dict_cost / 10u, VIME_SPELLING);
    }

    std::vector<Suggestion> en_items;
    if (!pad && allow_english && keys.size() <= 32) {
        const auto latin_keys = to_english_letters(keys);
        if (latin_keys.size() >= 2) {
            std::optional<std::pair<uint32_t, std::string>> exact_en;
            dict.lookup(latin, latin_keys, false, false, [&](const Word &w) {
                if (!exact_en || w.cost < exact_en->first)
                    exact_en = {w.cost, std::string(w.text)};
                return true;
            });
            if (exact_en && (!korean_match || exact_en->first <= 11500))
                en_items.push_back({exact_en->second, reading, exact_en->first + 500u, VIME_MIXED_ENGLISH});
            if (!korean_match && latin_keys.size() >= 3) {
                std::vector<std::pair<uint32_t, std::string>> comps;
                size_t scanned = 0;
                dict.lookup(latin, latin_keys, false, true, [&](const Word &w) {
                    ++scanned;
                    if (w.key != latin_keys && (!exact_en || w.text != exact_en->second)) {
                        comps.emplace_back(w.cost, std::string(w.text));
                    }
                    return scanned < 4000;
                });
                std::sort(comps.begin(), comps.end());
                for (size_t i = 0; i < comps.size() && en_items.size() < 3u; ++i) {
                    if (std::any_of(en_items.begin(), en_items.end(), [&](const Suggestion &s) {
                        return s.text == comps[i].second;
                    })) continue;
                    en_items.push_back({comps[i].second, reading, 12000u + uint32_t(i),
                                        VIME_MIXED_ENGLISH | VIME_COMPLETION});
                }
            }
        }
    }

    results.insert(results.begin(), {display, reading, 0, VIME_LITERAL});
    if (!en_items.empty()) {
        const size_t slot = korean_match ? std::min<size_t>(2, results.size()) : 0u;
        results.insert(results.begin() + std::ptrdiff_t(slot), en_items.begin(), en_items.end());
    }
    return results;
}

std::string Hangul::jamo_reading(std::string_view text) {
    std::u32string chars;
    return decode(text, chars) ? encode(decompose(chars)) : std::string{};
}
} // namespace vime
