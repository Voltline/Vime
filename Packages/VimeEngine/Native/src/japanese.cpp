#include "japanese.hpp"
#include <algorithm>
#include <cstdio>
#include <limits>
#include <tuple>
#include <unordered_map>
#include <unordered_set>

namespace vime {
namespace {
using Map = std::unordered_map<std::u32string, std::u32string>;
Map spellings() {
    Map result;
    auto row = [&](std::u32string stem, std::u32string_view kana, std::u32string_view vowels = U"aiueo") {
        for (size_t i = 0; i < vowels.size(); ++i)
            if (kana[i] != U' ') result[stem + vowels[i]] = kana[i];
    };
    row(U"", U"あいうえお");
    row(U"k", U"かきくけこ"); row(U"g", U"がぎぐげご");
    row(U"s", U"さしすせそ"); row(U"z", U"ざじずぜぞ");
    row(U"t", U"たちつてと"); row(U"d", U"だぢづでど");
    row(U"n", U"なにぬねの"); row(U"h", U"はひふへほ");
    row(U"b", U"ばびぶべぼ"); row(U"p", U"ぱぴぷぺぽ");
    row(U"m", U"まみむめも"); row(U"y", U"や ゆよ", U"aiuo");
    row(U"r", U"らりるれろ"); row(U"w", U"わ   を");
    row(U"c", U"かしくせこ");
    for (std::u32string prefix : {U"x", U"l"}) {
        row(prefix, U"ぁぃぅぇぉ");
        row(prefix + U"y", U"ゃゅょ", U"auo");
        row(prefix + U"k", U"ゕゖ", U"ae");
        result[prefix + U"tu"] = result[prefix + U"tsu"] = U"っ";
        result[prefix + U"wa"] = U"ゎ";
    }
    auto group = [&](std::u32string stem, char32_t first,
                     std::u32string_view suffixes = U"ゃぃゅぇょ") {
        for (size_t i = 0; i < 5; ++i) {
            auto &item = result[stem + U"aiueo"[i]];
            item = first;
            if (suffixes[i] != U' ') item += suffixes[i];
        }
    };
    for (auto c : std::u32string_view(U"kgsztdnhbpmr")) {
        std::u32string stem(1, c);
        group(stem + U"y", result.at(stem + U'i')[0]);
    }
    group(U"ch", U'ち', U"ゃ ゅぇょ"); group(U"cy", U'ち');
    group(U"sh", U'し', U"ゃ ゅぇょ"); group(U"j", U'じ', U"ゃ ゅぇょ");
    group(U"jy", U'じ'); group(U"f", U'ふ', U"ぁぃ ぇぉ");
    group(U"fy", U'ふ');
    group(U"v", U'ゔ', U"ぁぃ ぇぉ"); group(U"vy", U'ゔ');
    group(U"ts", U'つ', U"ぁぃ ぇぉ");
    group(U"th", U'て'); group(U"dh", U'で'); group(U"wh", U'う', U"ぁぃ ぇぉ");
    group(U"tw", U'と', U"ぁぃぅぇぉ"); group(U"dw", U'ど', U"ぁぃぅぇぉ");
    group(U"kw", U'く', U"ぁぃぅぇぉ"); group(U"gw", U'ぐ', U"ぁぃぅぇぉ");
    result[U"wi"] = U"うぃ"; result[U"we"] = U"うぇ"; result[U"ye"] = U"いぇ";
    result[U"wyi"] = U"ゐ"; result[U"wye"] = U"ゑ"; result[U"wu"] = U"う";
    result[U"-"] = U"ー"; result[U"xn"] = U"ん";
    return result;
}

const Map &romaji_table() {
    static const auto table = spellings();
    return table;
}

inline bool is_pure_hiragana(char32_t c) {
    return (c >= U'ぁ' && c <= U'ゖ') || c == U'ー';
}

inline bool is_ascii_lower(char32_t c) {
    return c >= U'a' && c <= U'z';
}

inline bool is_ascii_letter(char32_t c) {
    return (c >= U'a' && c <= U'z') || (c >= U'A' && c <= U'Z');
}

// True when the romaji converter left an unconverted ASCII letter before the
// unfinished tail at the end (e.g. jingji -> じんgじ, not nanim -> なにm).
bool leaves_letters_in_kana(std::u32string_view kana) {
    size_t end = kana.size();
    while (end > 0 && is_ascii_letter(kana[end - 1])) --end;
    for (size_t i = 0; i < end; ++i)
        if (is_ascii_letter(kana[i])) return true;
    return false;
}

bool has_strong_pinyin_clue(std::string_view text) {
    if (text.find('q') != text.npos) return true;
    for (auto clue : {"xi", "xu", "zh", "lv", "nv", "uang", "iang", "iong"})
        if (text.find(clue) != text.npos) return true;
    return false;
}

bool has_pinyin_medial(std::string_view text) {
    for (auto pair : {"ia", "ie", "io", "ua", "ue", "uo"})
        if (text.find(pair) != text.npos) return true;
    return false;
}

// Expand geminated on'yomi ending in っ (e.g. 察: さっ -> さつ) to recover
// compound readings in VIME_JA.
void expand_sokuon_readings(std::string_view base_reading, std::vector<std::string> &out) {
    out.emplace_back(base_reading);
    static constexpr std::string_view sokuon = "っ";
    if (base_reading.size() > sokuon.size() && base_reading.ends_with(sokuon)) {
        const auto stem = base_reading.substr(0, base_reading.size() - sokuon.size());
        for (auto tail : {"つ", "く", "ち", "き"})
            out.push_back(std::string(stem) + tail);
    }
}
} // namespace

bool transcribe(KanaInput &input, bool romaji) {
    const auto &table = romaji_table();
    const std::u32string_view keys(input.keys);
    constexpr std::u32string_view vowels = U"aiueoy";
    auto emit = [&](std::u32string_view kana, size_t end) {
        input.kana.append(kana);
        input.ends.resize(input.kana.size() + 1);
        input.ends.back() = uint32_t(end);
    };
    bool pending_n = false;
    for (size_t i = 0; i < keys.size();) {
        char32_t c = keys[i];
        if (c == U'－' || c == U'‐' || (!romaji && c == U'-')) c = U'ー';
        if (is_key(VIME_JA, c)) {
            if (c >= U'ァ' && c <= U'ヶ') c -= 0x60;
            emit({&c, 1}, ++i);
            continue;
        }
        if (japanese_digit(c) || (c >= U'A' && c <= U'Z')) {
            emit({&c, 1}, ++i);
            continue;
        }
        if (romaji && (c == U'ü' || c == U'Ü')) {
            emit({&c, 1}, ++i);
            continue;
        }
        if (!romaji || ((c < U'a' || c > U'z') && c != U'-')) return false;
        char32_t next = i + 1 < keys.size() ? keys[i + 1] : 0;
        if (c == U'n' && vowels.find(next) == vowels.npos) {
            pending_n = !next;
            // "nn" can become "n + na" on the next key. Reparse that suffix.
            if (next == U'\'' || (next == U'n' && (i + 2 == keys.size() ||
                vowels.find(keys[i + 2]) == vowels.npos))) ++i;
            emit(U"ん", ++i);
            continue;
        }
        if ((c == next && c != U'-' && vowels.find(c) == vowels.npos) ||
            (c == U't' && keys.substr(i, 3) == U"tch")) {
            emit(U"っ", ++i);
            continue;
        }
        size_t n = std::min<size_t>(4, keys.size() - i);
        while (n) {
            auto found = table.find(std::u32string(keys.substr(i, n)));
            if (found != table.end()) {
                i += n;
                emit(found->second, i);
                break;
            }
            --n;
        }
        if (!n) emit({&c, 1}, ++i);
    }
    input.display = encode(input.kana);
    if (pending_n) input.display.replace(input.display.size() - 3, 3, "n");
    return true;
}

std::u32string backspace_keys(const KanaInput &input, bool romaji) {
    auto keys = input.keys;
    if (!romaji || input.kana.empty()) {
        if (!keys.empty()) keys.pop_back();
        return keys;
    }
    const char32_t last = input.kana.back();
    const bool typing = (last >= U'a' && last <= U'z') || last == U'ü' || last == U'\'' ||
                        (last == U'ん' && input.display != encode(input.kana));
    if (typing) {
        keys.pop_back();
        return keys;
    }
    // Keep the longest run of keys that still spells the kana before it.
    const size_t keep = input.kana.size() - 1;
    for (size_t j = keep + 1; j-- > 0;) {
        if (j && input.ends[j] == 0) continue;
        KanaInput prefix;
        prefix.keys = input.keys.substr(0, input.ends[j]);
        if (!transcribe(prefix, true) || prefix.kana != input.kana.substr(0, j) ||
            prefix.display != encode(prefix.kana)) continue;
        return prefix.keys + input.kana.substr(j, keep - j);
    }
    return input.kana.substr(0, keep);
}

std::string to_halfwidth_katakana(std::u32string_view kana) {
    static constexpr std::u32string_view table[86] = {
        U"ｧ",  U"ｱ",  U"ｨ",  U"ｲ",  U"ｩ",  U"ｳ",  U"ｪ",  U"ｴ",  U"ｫ",  U"ｵ",
        U"ｶ",  U"ｶﾞ", U"ｷ",  U"ｷﾞ", U"ｸ",  U"ｸﾞ", U"ｹ",  U"ｹﾞ", U"ｺ",  U"ｺﾞ",
        U"ｻ",  U"ｻﾞ", U"ｼ",  U"ｼﾞ", U"ｽ",  U"ｽﾞ", U"ｾ",  U"ｾﾞ", U"ｿ",  U"ｿﾞ",
        U"ﾀ",  U"ﾀﾞ", U"ﾁ",  U"ﾁﾞ", U"ｯ",  U"ﾂ",  U"ﾂﾞ", U"ﾃ",  U"ﾃﾞ", U"ﾄ",  U"ﾄﾞ",
        U"ﾅ",  U"ﾆ",  U"ﾇ",  U"ﾈ",  U"ﾉ",
        U"ﾊ",  U"ﾊﾞ", U"ﾊﾟ", U"ﾋ",  U"ﾋﾞ", U"ﾋﾟ", U"ﾌ",  U"ﾌﾞ", U"ﾌﾟ",
        U"ﾍ",  U"ﾍﾞ", U"ﾍﾟ", U"ﾎ",  U"ﾎﾞ", U"ﾎﾟ",
        U"ﾏ",  U"ﾐ",  U"ﾑ",  U"ﾒ",  U"ﾓ",
        U"ｬ",  U"ﾔ",  U"ｭ",  U"ﾕ",  U"ｮ",  U"ﾖ",
        U"ﾗ",  U"ﾘ",  U"ﾙ",  U"ﾚ",  U"ﾛ",
        U"ﾜ",  U"ﾜ",  U"ｲ",  U"ｴ",  U"ｦ",  U"ﾝ",  U"ｳﾞ", U"ｶ",  U"ｹ",
    };
    if (kana.empty()) return {};
    std::u32string out;
    out.reserve(kana.size() * 2);
    bool has_kana = false;
    for (char32_t c : kana) {
        if (c >= U'ぁ' && c <= U'ゖ') c += 0x60;
        if (c >= U'ァ' && c <= U'ヶ') {
            out += table[c - U'ァ'];
            has_kana = true;
        } else if (c == U'ー') {
            out += U'ｰ';
            has_kana = true;
        } else if (c >= U'0' && c <= U'9') {
            out += c;
        } else if (c >= U'０' && c <= U'９') {
            out += U'0' + (c - U'０');
        } else {
            return {};
        }
    }
    return has_kana ? encode(out) : std::string{};
}

std::string to_fullwidth_ascii(std::u32string_view keys) {
    if (keys.empty()) return {};
    std::u32string out;
    out.reserve(keys.size());
    bool has_alnum = false;
    for (char32_t c : keys) {
        if (c < 0x20 || c > 0x7E) return {};
        if ((c >= U'0' && c <= U'9') || is_ascii_letter(c)) has_alnum = true;
        out += (c == 0x20) ? U'　' : (c + 0xFEE0);
    }
    return has_alnum ? encode(out) : std::string{};
}

std::vector<std::u32string> n_reading_alternatives(const KanaInput &input) {
    std::vector<std::u32string> alternatives;
    const auto &keys = input.keys;
    if (keys.size() < 2) return alternatives;
    constexpr std::u32string_view vowels = U"aiueoy";
    auto is_vowel_or_y = [&](size_t idx) {
        return idx < keys.size() && vowels.find(keys[idx]) != vowels.npos;
    };
    auto try_alt = [&](std::u32string alt_keys) {
        if (alternatives.size() >= 4) return;
        KanaInput candidate;
        candidate.keys = std::move(alt_keys);
        if (!transcribe(candidate, true) || candidate.kana.empty() || candidate.kana == input.kana) return;
        if (std::any_of(candidate.kana.begin(), candidate.kana.end(), is_ascii_lower)) return;
        if (std::find(alternatives.begin(), alternatives.end(), candidate.kana) != alternatives.end()) return;
        alternatives.push_back(std::move(candidate.kana));
    };
    for (size_t i = 0; i < keys.size() && alternatives.size() < 4; ++i) {
        if (keys[i] != U'n' || (i > 0 && keys[i - 1] == U'n')) continue;
        if (i + 2 < keys.size() && keys[i + 1] == U'n' && is_vowel_or_y(i + 2)) {
            // nn + vowel/y defaults to ん+n-row; also offer ん+vowel/y (rennai -> れんあい).
            std::u32string alt = keys;
            alt[i + 1] = U'\'';
            try_alt(std::move(alt));
        } else if (i + 1 < keys.size() && is_vowel_or_y(i + 1)) {
            // Single n + vowel/y: offer both ん+vowel/y (renai -> れんあい)
            // and ん+n-row (konichiha -> こんにちは).
            std::u32string boundary = keys;
            boundary.insert(i + 1, 1, U'\'');
            try_alt(std::move(boundary));
            std::u32string nasal = keys;
            nasal.insert(i + 1, 1, U'n');
            try_alt(std::move(nasal));
        }
    }
    return alternatives;
}

bool slice_kana_input(const KanaInput &input, uint32_t consumed_keys, KanaInput &out) {
    out = {};
    if (!consumed_keys || consumed_keys > input.keys.size()) return false;
    size_t kana_len = 0;
    for (size_t i = 1; i < input.ends.size(); ++i) {
        if (input.ends[i] == consumed_keys) {
            kana_len = i;
            break;
        }
    }
    if (!kana_len || kana_len > input.kana.size()) return false;
    out.keys = input.keys.substr(0, consumed_keys);
    out.kana = input.kana.substr(0, kana_len);
    out.ends.assign(input.ends.begin(), input.ends.begin() + std::ptrdiff_t(kana_len + 1));
    out.display = encode(out.kana);
    const bool pending_n = !out.keys.empty() && out.keys.back() == U'n' &&
                           !out.kana.empty() && out.kana.back() == U'ん' &&
                           (out.keys.size() == 1 ||
                            (out.keys[out.keys.size() - 2] != U'n' && out.keys[out.keys.size() - 2] != U'x'));
    if (pending_n && out.display.size() >= 3)
        out.display.replace(out.display.size() - 3, 3, "n");
    return true;
}
static int month_length(int year, int month) {
    static constexpr int days[] = {0,31,28,31,30,31,30,31,31,30,31,30,31};
    const bool leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    return days[month] + (month == 2 && leap);
}

bool valid_date(uint32_t date) {
    const auto month = date / 100 % 100, day = date % 100;
    return date >= 10101 && date <= 99991231 && month >= 1 && month <= 12 &&
           day >= 1 && int(day) <= month_length(date / 10000, month);
}

static std::string date_text(uint32_t date, int delta, bool slash = false) {
    int year = int(date / 10000), month = int(date / 100 % 100), day = int(date % 100) + delta;
    if (day > month_length(year, month)) {
        day = 1;
        if (++month > 12) { ++year; month = 1; }
    } else if (!day) {
        if (!--month) { --year; month = 12; }
        day = month_length(year, month);
    }
    if (slash) {
        char buf[16];
        std::snprintf(buf, sizeof(buf), "%04d/%02d/%02d", year, month, day);
        return buf;
    }
    return std::to_string(year) + "年" + std::to_string(month) + "月" + std::to_string(day) + "日";
}

// Group by powers of ten thousand without parsing into a fixed-size integer.
std::vector<std::string> number_forms(std::u32string_view keys) {
    if (keys.empty() || keys.size() > 20 || !std::all_of(keys.begin(), keys.end(), japanese_digit))
        return {};
    std::u32string ordinary, formal, sequence;
    bool nonzero = false;
    for (size_t i = 0; i < keys.size(); ++i) {
        unsigned digit = keys[i] - (keys[i] >= U'０' ? U'０' : U'0');
        char32_t glyph = U"〇一二三四五六七八九"[digit];
        sequence += glyph;
        size_t power = keys.size() - i - 1, place = power % 4;
        if (digit) {
            nonzero = true;
            if (!place || digit != 1) ordinary += glyph;
            formal += U"零壱弐参四五六七八九"[digit];
            if (place) {
                ordinary += U"十百千"[place - 1];
                formal += U"拾百千"[place - 1];
            }
        }
        if (!place && power && nonzero) {
            ordinary += U"万億兆京"[power / 4 - 1];
            formal += U"萬億兆京"[power / 4 - 1];
            nonzero = false;
        }
    }
    if (sequence == U"〇") return {"〇", "零"};
    if (sequence.front() == U'〇') return {encode(sequence)};
    std::vector<std::string> forms{encode(ordinary)};
    if (sequence != ordinary) forms.push_back(encode(sequence));
    if (formal != ordinary && formal != sequence) forms.push_back(encode(formal));
    return forms;
}

static std::vector<std::string> unit_forms(std::u32string_view kana) {
    static const std::unordered_map<std::string_view, std::vector<std::string_view>> units{
        {"きろ", {"km", "kg"}}, {"きろめーとる", {"km"}}, {"めーとる", {"m"}},
        {"せんち", {"cm"}}, {"せんちめーとる", {"cm"}}, {"みり", {"mm", "mg", "mL"}},
        {"みりめーとる", {"mm"}}, {"へいほうめーとる", {"m²"}}, {"へいべい", {"m²"}},
        {"へいほうきろめーとる", {"km²"}}, {"りっぽうめーとる", {"m³"}}, {"りゅうべい", {"m³"}},
        {"へくたーる", {"ha"}}, {"ぐらむ", {"g"}}, {"きろぐらむ", {"kg"}}, {"みりぐらむ", {"mg"}},
        {"とん", {"t"}}, {"りっとる", {"L"}}, {"みりりっとる", {"mL"}}, {"しーしー", {"cc"}},
        {"えん", {"円", "¥", "￥"}}, {"どる", {"$"}}, {"ゆーろ", {"€"}}, {"ぽんど", {"£"}},
        {"うぉん", {"₩"}}, {"ぱーせんと", {"%", "％"}}, {"ど", {"℃", "°"}}, {"せっし", {"℃"}},
        {"かし", {"℉"}}, {"じそく", {"km/h"}}, {"へくとぱすかる", {"hPa"}}, {"ばいと", {"B"}},
        {"きろばいと", {"KB"}}, {"めがばいと", {"MB"}}, {"ぎがばいと", {"GB"}}, {"てらばいと", {"TB"}},
        {"へるつ", {"Hz"}}, {"きろへるつ", {"kHz"}}, {"めがへるつ", {"MHz"}}, {"ぎがへるつ", {"GHz"}},
        {"わっと", {"W"}}, {"きろわっと", {"kW"}}, {"ぼると", {"V"}}, {"あんぺあ", {"A"}},
        {"かろりー", {"cal"}}, {"きろかろりー", {"kcal"}}, {"でしべる", {"dB"}}
    };
    size_t first = 0;
    while (first < kana.size() && japanese_digit(kana[first])) ++first;
    if (first == kana.size() || kana.size() - first > 10) return {};
    auto found = units.find(encode(kana.substr(first)));
    if (found == units.end()) return {};
    auto prefix = encode(kana.substr(0, first));
    std::vector<std::string> results;
    for (auto suffix : found->second) results.push_back(prefix + std::string(suffix));
    return results;
}

std::vector<JapaneseChoice> supplemental(const Dictionary &dict, const KanaInput &input,
                                         uint32_t options, uint32_t date) {
    std::vector<JapaneseChoice> result;
    if (input.keys.empty()) return result;
    const auto reading = encode(input.kana);
    const auto original = encode(input.keys);

    bool primary_checked = false;
    bool primary_whole = false;
    uint32_t primary_best_cost = std::numeric_limits<uint32_t>::max();
    auto check_primary = [&]() {
        if (primary_checked) return;
        primary_checked = true;
        dict.lookup(VIME_JA, reading, false, false, [&](const Word &w) {
            primary_whole = true;
            if (w.cost < primary_best_cost) primary_best_cost = w.cost;
            return true;
        });
    };

    auto push_unique = [&](std::string text, std::string rdg, uint32_t flags, uint32_t cost, size_t rank) {
        if (std::any_of(result.begin(), result.end(), [&](const auto &item) { return item.text == text; }))
            return false;
        result.push_back({std::move(text), std::move(rdg), flags, cost, rank});
        return true;
    };

    bool has_high_pinyin = false;
    if (options & VIME_PINYIN_KANJI) {
        std::string normalized;
        normalized.reserve(input.keys.size());
        bool valid_pinyin = true;
        bool has_umlaut = false;
        for (char32_t c : input.keys) {
            if (c >= U'a' && c <= U'z') {
                normalized += char(c);
            } else if (c == U'ü' || c == U'Ü') {
                normalized += 'v';
                has_umlaut = true;
            } else {
                valid_pinyin = false;
                break;
            }
        }
        if (valid_pinyin && !normalized.empty() && normalized.size() <= max_reading) {
            check_primary();
            const bool whole = primary_whole;
            const bool strong = has_umlaut || has_strong_pinyin_clue(normalized) ||
                                leaves_letters_in_kana(input.kana);
            const bool pinyin_final = !whole && normalized.find("ian") != normalized.npos;
            const bool pinyin_medial = !whole && has_pinyin_medial(normalized);
            const bool high_tier = strong || pinyin_final || pinyin_medial;
            const size_t pinyin_start = result.size();
            auto pinyin_added = [&]() { return result.size() - pinyin_start; };

            // Stage A: exact whole-string jpinyin match.
            if (high_tier || normalized.size() >= 6) {
                const size_t limit = high_tier ? 5u : 2u;
                dict.lookup(jpinyin, normalized, false, false, [&](const Word &word) {
                    if (!high_tier && (word.text.size() < 6 || word.cost > 5600)) return true;
                    push_unique(std::string(word.text), std::string(word.reading),
                                VIME_PINYIN_KANJI, word.cost, (high_tier ? 0u : 3u) + pinyin_added());
                    return pinyin_added() < limit;
                });
                if (high_tier && pinyin_added() > 0) has_high_pinyin = true;
            }

            // Stage B: incomplete last-syllable prefix lookup (e.g. jianch -> 検査 / 検察).
            if (pinyin_added() == 0 && high_tier && normalized.size() >= 4) {
                struct Entry { uint32_t cost; std::string text; std::string rdg; };
                std::vector<Entry> pool;
                size_t scanned = 0;
                dict.lookup(jpinyin, normalized, false, true, [&](const Word &word) {
                    ++scanned;
                    if (word.text.size() >= 6 && word.cost <= 7000)
                        pool.push_back({word.cost, std::string(word.text), std::string(word.reading)});
                    return scanned < 64;
                });
                std::sort(pool.begin(), pool.end(), [](const Entry &a, const Entry &b) {
                    return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
                });
                for (auto &e : pool) {
                    if (pinyin_added() >= 5u) break;
                    push_unique(std::move(e.text), std::move(e.rdg), VIME_PINYIN_KANJI,
                                e.cost, pinyin_added());
                }
                if (pinyin_added() > 0) has_high_pinyin = true;
            }

            // Stage C: pinyin stem + romaji suffix (particles, okurigana, or Japanese kanji reading:
            // e.g. tushuguanno -> 図書館の, jiansatsu -> 検察, tianhata -> 田畑).
            if (pinyin_added() == 0 && normalized.size() >= 3) {
                auto common_suffix = [](std::string_view s) {
                    static constexpr std::string_view particles[] = {
                        "の", "は", "が", "を", "に", "で", "と", "も", "へ",
                        "から", "まで", "する", "した", "して", "な", "だ", "です", "ます"};
                    for (auto p : particles) if (s == p) return true;
                    return false;
                };
                for (size_t split = normalized.size() - 1; split >= 2 && pinyin_added() < (high_tier ? 5u : 2u); --split) {
                    auto prefix = std::string_view(normalized).substr(0, split);
                    auto suffix = std::string_view(normalized).substr(split);
                    KanaInput okuri;
                    if (!decode(suffix, okuri.keys) || !transcribe(okuri, true) || okuri.kana.empty()) continue;
                    if (!std::all_of(okuri.kana.begin(), okuri.kana.end(), is_pure_hiragana)) continue;
                    const auto suffix_hira = encode(okuri.kana);
                    const bool prefix_high = has_strong_pinyin_clue(prefix) ||
                                             (!whole && (prefix.find("ian") != prefix.npos || has_pinyin_medial(prefix)));
                    const bool tier_high = prefix_high || high_tier;
                    if (!tier_high && prefix.size() < 4) continue;

                    struct Entry { uint32_t cost; std::string text; std::string rdg; };
                    std::vector<Entry> candidates;
                    std::unordered_map<std::string, std::vector<std::string>> by_reading;
                    size_t stem_count = 0;
                    dict.lookup(jpinyin, prefix, false, false, [&](const Word &word) {
                        if (++stem_count > 48) return false;
                        if (tier_high || word.cost <= 5600) {
                            if (word.text.size() >= 6 && common_suffix(suffix_hira)) {
                                candidates.push_back({word.cost + 100,
                                                      std::string(word.text) + suffix_hira,
                                                      std::string(word.reading) + suffix_hira});
                            }
                        }
                        std::vector<std::string> readings;
                        expand_sokuon_readings(word.reading, readings);
                        for (auto &r : readings) {
                            auto &surfaces = by_reading[r];
                            if (std::find(surfaces.begin(), surfaces.end(), word.text) == surfaces.end())
                                surfaces.emplace_back(word.text);
                        }
                        return true;
                    });
                    for (const auto &[stem_reading, surfaces] : by_reading) {
                        const std::string combined_reading = stem_reading + suffix_hira;
                        dict.lookup(VIME_JA, combined_reading, false, false, [&](const Word &ja_word) {
                            for (const auto &stem : surfaces) {
                                if (ja_word.text.size() <= stem.size() || !ja_word.text.starts_with(stem)) continue;
                                const bool exact_okuri = (ja_word.text == stem + suffix_hira);
                                if (!exact_okuri && !(tier_high && ja_word.cost <= 6000)) continue;
                                if (!tier_high && ja_word.cost > 5600) continue;
                                candidates.push_back({ja_word.cost, std::string(ja_word.text), combined_reading});
                                break;
                            }
                            return true;
                        });
                    }
                    if (!candidates.empty()) {
                        std::sort(candidates.begin(), candidates.end(), [](const Entry &a, const Entry &b) {
                            return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
                        });
                        const size_t limit = tier_high ? 5u : 2u;
                        for (auto &c : candidates) {
                            if (pinyin_added() >= limit) break;
                            push_unique(std::move(c.text), std::move(c.rdg), VIME_PINYIN_KANJI,
                                        c.cost, (tier_high ? 0u : 3u) + pinyin_added());
                        }
                        if (tier_high && pinyin_added() > 0) has_high_pinyin = true;
                    }
                }
            }

            // Stage D: romaji left + pinyin right (e.g. kencha -> 検察).
            if (pinyin_added() == 0 && normalized.size() >= 4 && normalized.size() <= 16) {
                struct Entry { uint32_t cost; std::string text; std::string rdg; bool high; };
                std::vector<Entry> candidates;
                for (size_t split = 2; split + 3 <= normalized.size(); ++split) {
                    auto left = std::string_view(normalized).substr(0, split);
                    auto right = std::string_view(normalized).substr(split);
                    KanaInput left_in;
                    if (!decode(left, left_in.keys) || !transcribe(left_in, true) || left_in.kana.size() < 2) continue;
                    if (!std::all_of(left_in.kana.begin(), left_in.kana.end(), is_pure_hiragana)) continue;
                    const auto left_hira = encode(left_in.kana);
                    const bool right_high = strong || has_strong_pinyin_clue(right) ||
                                            (!whole && right.find("ian") != right.npos);
                    std::unordered_map<std::string, std::vector<std::string>> by_reading;
                    size_t stem_count = 0;
                    dict.lookup(jpinyin, right, false, false, [&](const Word &word) {
                        if (++stem_count > 48) return false;
                        std::vector<std::string> readings;
                        expand_sokuon_readings(word.reading, readings);
                        for (auto &r : readings) {
                            auto &surfaces = by_reading[r];
                            if (std::find(surfaces.begin(), surfaces.end(), word.text) == surfaces.end())
                                surfaces.emplace_back(word.text);
                        }
                        return true;
                    });
                    const uint32_t max_cost = right_high ? 7000u : 6000u;
                    for (const auto &[tail_reading, surfaces] : by_reading) {
                        const std::string combined_reading = left_hira + tail_reading;
                        dict.lookup(VIME_JA, combined_reading, false, false, [&](const Word &ja_word) {
                            if (ja_word.cost > max_cost) return true;
                            for (const auto &tail : surfaces) {
                                if (ja_word.text.size() <= tail.size() || !ja_word.text.ends_with(tail)) continue;
                                candidates.push_back({ja_word.cost, std::string(ja_word.text),
                                                      combined_reading, right_high});
                                break;
                            }
                            return true;
                        });
                    }
                }
                if (!candidates.empty()) {
                    std::sort(candidates.begin(), candidates.end(), [](const Entry &a, const Entry &b) {
                        return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
                    });
                    for (auto &c : candidates) {
                        const size_t limit = c.high ? 5u : 2u;
                        if (pinyin_added() >= limit) break;
                        push_unique(std::move(c.text), std::move(c.rdg), VIME_PINYIN_KANJI,
                                    c.cost, (c.high ? 0u : 3u) + pinyin_added());
                        if (c.high) has_high_pinyin = true;
                    }
                }
            }

            // Stage E: two-word pinyin compound (e.g. jingjiwenti -> 経済問題).
            if (pinyin_added() == 0 && strong && normalized.size() >= 6 && normalized.size() <= 24) {
                struct WordCopy { uint32_t cost; std::string text; std::string rdg; };
                std::vector<WordCopy> combined;
                for (size_t split = normalized.size() - 2; split >= 2; --split) {
                    auto left = std::string_view(normalized).substr(0, split);
                    auto right = std::string_view(normalized).substr(split);
                    std::vector<WordCopy> left_words, right_words;
                    dict.lookup(jpinyin, left, false, false, [&](const Word &w) {
                        if (w.text.size() >= 6)
                            left_words.push_back({w.cost, std::string(w.text), std::string(w.reading)});
                        return left_words.size() < 4;
                    });
                    if (left_words.empty()) continue;
                    dict.lookup(jpinyin, right, false, false, [&](const Word &w) {
                        if (w.text.size() >= 6)
                            right_words.push_back({w.cost, std::string(w.text), std::string(w.reading)});
                        return right_words.size() < 4;
                    });
                    if (right_words.empty()) continue;
                    for (const auto &lw : left_words) {
                        for (const auto &rw : right_words) {
                            combined.push_back({lw.cost + rw.cost, lw.text + rw.text, lw.rdg + rw.rdg});
                        }
                    }
                }
                if (!combined.empty()) {
                    std::sort(combined.begin(), combined.end(), [](const WordCopy &a, const WordCopy &b) {
                        return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
                    });
                    for (auto &c : combined) {
                        if (pinyin_added() >= 5u) break;
                        push_unique(std::move(c.text), std::move(c.rdg), VIME_PINYIN_KANJI,
                                    c.cost, pinyin_added());
                    }
                    if (pinyin_added() > 0) has_high_pinyin = true;
                }
            }
        }
    }

    // Alternate romaji n-boundary candidates (renai/rennai -> 恋愛, konichiha -> こんにちは)
    // without altering the live preedit.
    if (!has_high_pinyin && input.keys.find(U'n') != std::u32string::npos) {
        auto alts = n_reading_alternatives(input);
        if (!alts.empty()) {
            check_primary();
            struct Entry { uint32_t cost; std::string text; std::string rdg; };
            std::vector<Entry> alt_matches;
            for (const auto &alt_kana : alts) {
                const auto alt_reading = encode(alt_kana);
                size_t scanned = 0;
                dict.lookup(VIME_JA, alt_reading, false, false, [&](const Word &w) {
                    if (++scanned > 16) return false;
                    if (w.cost > 6000) return true;
                    if (primary_whole && w.cost >= primary_best_cost) return true;
                    alt_matches.push_back({w.cost, std::string(w.text), alt_reading});
                    return true;
                });
            }
            if (!alt_matches.empty()) {
                std::sort(alt_matches.begin(), alt_matches.end(), [](const Entry &a, const Entry &b) {
                    return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
                });
                size_t added = 0;
                const size_t base_rank = primary_whole ? 1u : 0u;
                for (auto &e : alt_matches) {
                    if (added >= 3u) break;
                    if (push_unique(std::move(e.text), std::move(e.rdg), 0, e.cost, base_rank + added))
                        ++added;
                }
            }
        }
    }

    // Predictive completion for an unfinished trailing romaji consonant
    // (e.g. nanim -> 何も, gakk -> 学校, arigat -> ありがとう, konnichih -> こんにちは).
    if (!has_high_pinyin && input.kana.size() >= 3) {
        size_t tail = 0;
        while (tail < input.kana.size() && tail < 2 &&
               is_ascii_lower(input.kana[input.kana.size() - 1 - tail])) {
            ++tail;
        }
        const size_t settled_len = input.kana.size() - tail;
        if (tail > 0 && settled_len >= 2 &&
            std::all_of(input.kana.begin(), input.kana.begin() + std::ptrdiff_t(settled_len), is_pure_hiragana)) {
            const auto settled = encode(std::u32string_view(input.kana).substr(0, settled_len));
            const auto pending = std::u32string(std::u32string_view(input.kana).substr(settled_len));
            const auto &table = romaji_table();
            std::vector<std::string> prefixes;
            auto add_stem = [&](const std::u32string &stem) {
                for (char32_t v : std::u32string_view(U"aiueo")) {
                    auto it = table.find(stem + v);
                    if (it == table.end()) continue;
                    std::string p = settled + encode(it->second);
                    if (std::find(prefixes.begin(), prefixes.end(), p) == prefixes.end())
                        prefixes.push_back(std::move(p));
                }
            };
            add_stem(pending);
            if (pending == U"c") add_stem(U"ch");
            if (!prefixes.empty()) {
                struct Entry { uint32_t cost; std::string text; std::string rdg; };
                std::vector<Entry> pool;
                for (const auto &prefix : prefixes) {
                    size_t scanned = 0;
                    dict.lookup(VIME_JA, prefix, false, true, [&](const Word &w) {
                        ++scanned;
                        if (w.cost <= 7000)
                            pool.push_back({w.cost, std::string(w.text), std::string(w.reading)});
                        return scanned < 32;
                    });
                }
                std::sort(pool.begin(), pool.end(), [](const Entry &a, const Entry &b) {
                    return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
                });
                size_t added = 0;
                for (auto &e : pool) {
                    if (added >= 4u) break;
                    if (push_unique(std::move(e.text), std::move(e.rdg), 0, e.cost, added))
                        ++added;
                }
            }
        }
    }

    if (date && (reading == "きょう" || reading == "あした" || reading == "きのう")) {
        const int delta = reading == "きのう" ? -1 : reading == "あした" ? 1 : 0;
        result.push_back({date_text(date, delta), reading, VIME_CALENDAR, 5000, 2});
        result.push_back({date_text(date, delta, true), reading, VIME_CALENDAR, 5001, 3});
    }
    if (std::all_of(input.keys.begin(), input.keys.end(), japanese_digit)) {
        std::u32string wide, narrow, numerals;
        for (auto c : input.keys) {
            auto digit = c - (c >= U'０' ? U'０' : U'0');
            narrow += U'0' + digit;
            wide += U'０' + digit;
            numerals += U"〇一二三四五六七八九"[digit];
        }
        auto append = [&](std::string value) {
            auto rank = result.size();
            result.push_back({std::move(value), original, VIME_LITERAL, uint32_t(rank), rank});
        };
        append(original);
        if (encode(wide) != original) append(encode(wide));
        if (encode(narrow) != original) append(encode(narrow));
        if (input.keys.size() <= 20) {
            append(encode(numerals));
            for (auto &form : number_forms(input.keys))
                if (form != encode(numerals)) append(std::move(form));
        }
    } else {
        size_t rank = 2;
        for (auto &unit : unit_forms(input.kana))
            result.push_back({std::move(unit), reading, VIME_LITERAL, 5000, rank++});
        std::u32string katakana(input.kana);
        for (auto &c : katakana) if (c >= U'ぁ' && c <= U'ゖ') c += 0x60;
        if (std::all_of(input.kana.begin(), input.kana.end(), [](auto c) { return c >= 128; })) {
            result.push_back({reading, reading, VIME_LITERAL, 14000, 6});
            result.push_back({encode(katakana), reading, VIME_LITERAL, 15000, 7});
        }
        if (auto half = to_halfwidth_katakana(input.kana); !half.empty())
            result.push_back({std::move(half), reading, VIME_LITERAL, 16000, 8});
        if (options & VIME_MIXED_ENGLISH)
            result.push_back({original, original, VIME_LITERAL, 18000, 9});
        if (auto wide = to_fullwidth_ascii(input.keys); !wide.empty())
            result.push_back({std::move(wide), original, VIME_LITERAL, 19000, 10});
    }
    return result;
}

std::vector<JapaneseChoice> supplemental_prefix(const Dictionary &dict, const KanaInput &input,
                                                uint32_t consumed_keys, uint32_t options,
                                                uint32_t date) {
    if (!consumed_keys || consumed_keys == input.keys.size())
        return supplemental(dict, input, options, date);
    KanaInput prefix;
    if (!slice_kana_input(input, consumed_keys, prefix)) return {};
    return supplemental(dict, prefix, options, date);
}
} // namespace vime
