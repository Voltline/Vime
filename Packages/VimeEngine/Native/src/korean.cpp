#include "korean.hpp"
#include "english.hpp"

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

std::vector<Suggestion> Hangul::compose(const Dictionary &dict, bool pad) {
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
        if (results.size() > 12) results.pop_back();
    };
    bool korean_match = false;
    if (keys.size() >= 2) {
        dict.lookup(VIME_KOREAN, reading, false, true, [&](const Word &w) {
            korean_match = true;
            add(w.text, w.cost, VIME_COMPLETION);
            return true;
        });
        dict.lookup(ko_noun, reading, false, false, [&](const Word &) {
            bool coda = word.back() >= U'가' && word.back() <= U'힣' && (word.back() - U'가') % 28;
            add(display + (coda ? "은" : "는"), 8200, VIME_PARTICLE);
            add(display + (coda ? "이" : "가"), 8300, VIME_PARTICLE);
            add(display + (coda ? "을" : "를"), 8400, VIME_PARTICLE);
            return false;
        });
    }
    if (keys.size() <= 32) {
        constexpr auto physical = korean_plain;
        constexpr auto letters = qwerty;
        std::string latin_keys;
        for (size_t i = 0; i < keys.size(); ++i) {
            auto pos = physical.find(keys[i]);
            if (pos == physical.npos) { latin_keys.clear(); break; }
            latin_keys += letters[pos];
            if (keys.size() < 4 || keys.size() > 16) continue;
            for (int delta : {-1, 1}) {
                auto neighbor = pos + delta;
                if (neighbor >= physical.size() || (neighbor < 10) != (pos < 10) ||
                    (neighbor < 19) != (pos < 19)) continue;
                auto corrected = keys;
                corrected[i] = physical[neighbor];
                dict.lookup(VIME_KOREAN, encode(corrected), false, false, [&](const Word &w) {
                    add(w.text, w.cost + 2900, VIME_SPELLING);
                    return true;
                });
            }
        }
        if (!pad && latin_keys.size() >= 2) {
            dict.lookup(latin, latin_keys, false, false, [&](const Word &w) {
                add(w.text, w.cost + 500, VIME_MIXED_ENGLISH);
                return true;
            });
            if (!korean_match) {
                auto words = english_word(dict, latin_keys);
                for (size_t i = 0; i < std::min<size_t>(2, words.completions.size()); ++i)
                    add(words.completions[i], 12000 + uint32_t(i), VIME_MIXED_ENGLISH | VIME_COMPLETION);
            }
        }
    }
    results.insert(results.begin(), {display, reading, 0, VIME_LITERAL});
    return results;
}
} // namespace vime
