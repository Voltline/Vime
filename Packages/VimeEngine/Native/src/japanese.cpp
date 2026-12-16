#include "japanese.hpp"
#include "personal.hpp"
#include <algorithm>
#include <array>
#include <cmath>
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
    result[U"yi"] = U"い";
    result[U"wyi"] = U"ゐ"; result[U"wye"] = U"ゑ"; result[U"wu"] = U"う";
    group(U"q", U'く', U"ぁぃぅぇぉ"); group(U"qy", U'く'); group(U"qw", U'く', U"ぁぃぅぇぉ");
    group(U"hw", U'ふ', U"ぁぃ ぇぉ");
    group(U"fw", U'ふ', U"ぁぃぅぇぉ"); group(U"sw", U'す', U"ぁぃぅぇぉ"); group(U"zw", U'ず', U"ぁぃぅぇぉ");
    for (std::u32string prefix : {U"x", U"l"}) {
        group(prefix + U"w", U'ぅ', U" ぃ ぇぉ");
        result[prefix + U"wa"] = U"ゎ";
    }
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
        if (kana[i] >= U'a' && kana[i] <= U'z') return true;
    return false;
}

bool has_strong_pinyin_clue(std::string_view text) {
    if (text.find('q') != text.npos) return true;
    if (text.size() >= 4 && text.starts_with("yi")) return true;
    for (auto clue : {"xi", "xu", "zh", "lv", "nv", "uang", "iang", "iong"})
        if (text.find(clue) != text.npos) return true;
    return false;
}

bool has_pinyin_medial(std::string_view text) {
    for (auto pair : {"ia", "ie", "io", "ua", "ue", "uo"})
        if (text.find(pair) != text.npos) return true;
    return false;
}

bool romaji_cannot_spell(std::u32string_view kana) {
    size_t end = kana.size();
    while (end > 0 && is_ascii_letter(kana[end - 1])) --end;
    for (size_t i = 0; i < end; ++i)
        if (is_ascii_letter(kana[i])) return true;
    const size_t tail_len = kana.size() - end;
    if (tail_len <= 1) return false;
    if (tail_len == 2) {
        const auto a = kana[end], b = kana[end + 1];
        if (b == U'y' || b == U'h' || b == U'w' || b == U'Y' || b == U'H' || b == U'W') return false;
        const bool is_ts = (a == U't' || a == U'T') && (b == U's' || b == U'S');
        const bool is_xt_lt = (a == U'x' || a == U'X' || a == U'l' || a == U'L') && (b == U't' || b == U'T');
        return !is_ts && !is_xt_lt;
    }
    return true;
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
        if (japanese_digit(c) || (c >= U'A' && c <= U'Z') || japanese_symbol(c)) {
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
            // "n'" ends ん before a vowel (kan'i). "nn" always consumes both
            // n keys into ん (kanna -> かんあ, rennai -> れんあい, sonnna -> そんな,
            // kann'i -> かん'い).
            if (next == U'\'') {
                ++i;
            } else if (next == U'n') {
                ++i;
            }
            emit(U"ん", ++i);
            continue;
        }
        if ((c == next && c != U'-' && std::u32string_view(U"aiueon").find(c) == std::u32string_view::npos) ||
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
            // nn + vowel/y defaults to ん+vowel/y (konna -> こんあ, rennai -> れんあい);
            // also offer ん+n-row (kon'na -> こんな, ren'nai -> れんない, kon'nichiha -> こんにちは).
            std::u32string alt = keys;
            alt.insert(i + 1, 1, U'\'');
            try_alt(std::move(alt));
        } else if (i + 1 < keys.size() && is_vowel_or_y(i + 1)) {
            // Single n + vowel/y: offer both ん+vowel/y (renai -> れんあい)
            // and ん+n-row (ren'nai -> れんない, kon'nichiha -> こんにちは).
            std::u32string boundary = keys;
            boundary.insert(i + 1, 1, U'\'');
            try_alt(std::move(boundary));
            std::u32string nasal = keys;
            nasal.insert(i + 1, U"'n");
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

static int weekday_index(int y, int m, int d) {
    static constexpr int t[] = {0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4};
    if (m < 3) --y;
    return (y + y / 4 - y / 100 + y / 400 + t[m - 1] + d) % 7;
}

static std::vector<std::string> date_texts(uint32_t date, int delta) {
    int year = int(date / 10000), month = int(date / 100 % 100), day = int(date % 100) + delta;
    while (day > month_length(year, month)) {
        day -= month_length(year, month);
        if (++month > 12) { ++year; month = 1; }
    }
    while (day < 1) {
        if (!--month) { --year; month = 12; }
        day += month_length(year, month);
    }
    static constexpr std::string_view jp_wdays[] = {"日", "月", "火", "水", "木", "金", "土"};
    char slash[24];
    std::snprintf(slash, sizeof(slash), "%04d/%02d/%02d", year, month, day);
    const std::string jp = std::to_string(year) + "年" + std::to_string(month) + "月" + std::to_string(day) + "日";
    const std::string mdw = std::to_string(month) + "月" + std::to_string(day) + "日(" +
                            std::string(jp_wdays[size_t(weekday_index(year, month, day) % 7)]) + ")";
    std::vector<std::string> out{jp, slash, mdw};
    const int ymd = year * 10000 + month * 100 + day;
    auto push_era = [&](std::string_view era, int base_year) {
        const std::string yr = year == base_year ? "元年" : std::to_string(year - base_year + 1) + "年";
        out.push_back(std::string(era) + yr + std::to_string(month) + "月" + std::to_string(day) + "日");
    };
    if (ymd >= 20190501) push_era("令和", 2019);
    else if (ymd >= 19890108) push_era("平成", 1989);
    else if (ymd >= 19261225) push_era("昭和", 1926);
    return out;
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
    std::u32string normalized_unit(kana.substr(first));
    for (char32_t &c : normalized_unit)
        if (c == U'-' || c == U'－' || c == U'‐') c = U'ー';
    auto found = units.find(encode(normalized_unit));
    if (found == units.end()) return {};
    auto prefix = encode(kana.substr(0, first));
    std::vector<std::string> results;
    for (auto suffix : found->second) results.push_back(prefix + std::string(suffix));
    return results;
}

std::vector<JapaneseChoice> supplemental_impl(const Dictionary &dict, const KanaInput &input,
                                              uint32_t options, uint32_t date, bool pinyin_context) {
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
    std::vector<JapaneseChoice> deferred_low_pinyin;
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
            const bool strong = pinyin_context || has_umlaut || has_strong_pinyin_clue(normalized) ||
                                leaves_letters_in_kana(input.kana);
            const bool pinyin_final = !whole && normalized.find("ian") != normalized.npos;
            const bool pinyin_medial = !whole && has_pinyin_medial(normalized);
            const bool high_tier = strong || pinyin_final || pinyin_medial;
            const size_t pinyin_start = result.size();
            auto push_pinyin = [&](std::string text, std::string rdg, uint32_t flags, uint32_t cost,
                                   size_t rank, bool defer_low) -> bool {
                if (defer_low) {
                    auto dup = [&](const std::vector<JapaneseChoice> &v) {
                        return std::any_of(v.begin(), v.end(), [&](const auto &item) { return item.text == text; });
                    };
                    if (dup(result) || dup(deferred_low_pinyin)) return false;
                    deferred_low_pinyin.push_back({std::move(text), std::move(rdg), flags, cost, rank});
                    return true;
                }
                return push_unique(std::move(text), std::move(rdg), flags, cost, rank);
            };
            auto pinyin_added = [&]() { return (result.size() - pinyin_start) + deferred_low_pinyin.size(); };

            // Stage A: exact whole-string jpinyin match.
            if (high_tier || normalized.size() >= 6) {
                const size_t limit = high_tier ? 5u : 2u;
                dict.lookup(jpinyin, normalized, false, false, [&](const Word &word) {
                    if (!high_tier && (word.text.size() < 6 || word.cost > 5600)) return true;
                    push_pinyin(std::string(word.text), std::string(word.reading),
                                VIME_PINYIN_KANJI, word.cost, (high_tier ? 0u : 3u) + pinyin_added(), !high_tier);
                    return pinyin_added() < limit;
                });
                if (high_tier && pinyin_added() > 0) has_high_pinyin = true;
            }

            // Stage B: incomplete last-syllable prefix lookup (e.g. jianch -> 検査 / 検察).
            if (pinyin_added() == 0 && (strong || pinyin_final) && normalized.size() >= 4) {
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
                            push_pinyin(std::move(c.text), std::move(c.rdg), VIME_PINYIN_KANJI,
                                        c.cost, (tier_high ? 0u : 3u) + pinyin_added(), !tier_high);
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
                        push_pinyin(std::move(c.text), std::move(c.rdg), VIME_PINYIN_KANJI,
                                    c.cost, (c.high ? 0u : 3u) + pinyin_added(), !c.high);
                        if (c.high) has_high_pinyin = true;
                    }
                }
            }

            // Stage E: 2..4-word pinyin compound (e.g. jingjiwenti -> 経済問題).
            if (pinyin_added() == 0 && high_tier && normalized.size() >= 6 && normalized.size() <= 36) {
                struct WordPath { uint32_t cost; uint8_t words; std::string text; std::string rdg; };
                std::vector<std::vector<WordPath>> dp(normalized.size() + 1);
                dp[0].push_back({0, 0, {}, {}});
                for (size_t i = 0; i < normalized.size(); ++i) {
                    if (dp[i].empty()) continue;
                    for (size_t end = i + 2; end <= normalized.size() && end - i <= max_reading; ++end) {
                        auto span = std::string_view(normalized).substr(i, end - i);
                        std::vector<WordPath> hits;
                        dict.lookup(jpinyin, span, false, false, [&](const Word &w) {
                            if (w.text.size() >= 6)
                                hits.push_back({w.cost, 1, std::string(w.text), std::string(w.reading)});
                            return hits.size() < 4;
                        });
                        if (hits.empty()) continue;
                        for (const auto &prev : dp[i]) {
                            if (prev.words >= 4) continue;
                            for (const auto &h : hits) {
                                WordPath next{prev.cost + h.cost, uint8_t(prev.words + 1),
                                              prev.text + h.text, prev.rdg + h.rdg};
                                auto &slot = dp[end];
                                slot.push_back(std::move(next));
                            }
                        }
                        if (dp[end].size() > 6) {
                            std::partial_sort(dp[end].begin(), dp[end].begin() + 6, dp[end].end(),
                                              [](const WordPath &a, const WordPath &b) {
                                return std::tie(a.cost, a.words, a.text) < std::tie(b.cost, b.words, b.text);
                            });
                            dp[end].resize(6);
                        }
                    }
                }
                if (!dp.back().empty()) {
                    std::sort(dp.back().begin(), dp.back().end(), [](const WordPath &a, const WordPath &b) {
                        return std::tie(a.cost, a.words, a.text) < std::tie(b.cost, b.words, b.text);
                    });
                    for (auto &c : dp.back()) {
                        if (pinyin_added() >= 5u) break;
                        if (c.words >= 2) {
                            push_unique(std::move(c.text), std::move(c.rdg), VIME_PINYIN_KANJI,
                                        c.cost, pinyin_added());
                        }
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
                uint32_t best_alt_cost = UINT32_MAX;
                dict.lookup(VIME_JA, alt_reading, false, false, [&](const Word &w) {
                    if (++scanned > 16) return false;
                    if (w.cost > 6000) return true;
                    best_alt_cost = std::min(best_alt_cost, w.cost);
                    alt_matches.push_back({w.cost, std::string(w.text), alt_reading});
                    return true;
                });
                if (best_alt_cost != UINT32_MAX)
                    alt_matches.push_back({best_alt_cost + 1, alt_reading, alt_reading});
            }
            if (!alt_matches.empty()) {
                std::sort(alt_matches.begin(), alt_matches.end(), [](const Entry &a, const Entry &b) {
                    return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
                });
                size_t added = 0;
                const size_t base_rank = (primary_whole && primary_best_cost <= alt_matches.front().cost + 1200) ? 1u : 0u;
                for (auto &e : alt_matches) {
                    if (added >= 4u) break;
                    if (push_unique(std::move(e.text), std::move(e.rdg), 0, e.cost, base_rank + added))
                        ++added;
                }
            }
        }
    }

    // Predictive completion for short kana or an unfinished trailing romaji consonant.
    if (!has_high_pinyin && input.kana.size() >= 2) {
        size_t tail = 0;
        while (tail < input.kana.size() && tail < 2 &&
               is_ascii_lower(input.kana[input.kana.size() - 1 - tail])) {
            ++tail;
        }
        const size_t settled_len = input.kana.size() - tail;
        if (tail > 0 && settled_len >= 1 &&
            std::all_of(input.kana.begin(), input.kana.begin() + std::ptrdiff_t(settled_len), is_pure_hiragana)) {
            const auto settled = encode(std::u32string_view(input.kana).substr(0, settled_len));
            const auto pending = std::u32string(std::u32string_view(input.kana).substr(settled_len));
            const auto &table = romaji_table();
            std::vector<std::string> prefixes;
            const bool allow_geminate = input.kana[settled_len - 1] != U'っ' && pending.size() == 1 &&
                                        std::u32string_view(U"aiueon").find(pending[0]) == std::u32string_view::npos;
            auto add_stem = [&](const std::u32string &stem) {
                for (char32_t v : std::u32string_view(U"aiueo")) {
                    auto it = table.find(stem + v);
                    if (it == table.end()) continue;
                    std::string p = settled + encode(it->second);
                    if (std::find(prefixes.begin(), prefixes.end(), p) == prefixes.end())
                        prefixes.push_back(std::move(p));
                    if (allow_geminate) {
                        std::string gp = settled + "っ" + encode(it->second);
                        if (std::find(prefixes.begin(), prefixes.end(), gp) == prefixes.end())
                            prefixes.push_back(std::move(gp));
                    }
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
                    if (push_unique(std::move(e.text), std::move(e.rdg), VIME_COMPLETION, e.cost, added))
                        ++added;
                }
            }
        } else if (tail == 0 && input.kana.size() <= 6 &&
                   std::all_of(input.kana.begin(), input.kana.end(), is_pure_hiragana)) {
            struct Entry { uint32_t cost; std::string text; std::string rdg; };
            std::vector<Entry> pool;
            size_t scanned = 0;
            dict.lookup(VIME_JA, reading, false, true, [&](const Word &w) {
                ++scanned;
                if (w.reading.size() > reading.size() && w.cost <= 5200)
                    pool.push_back({w.cost, std::string(w.text), std::string(w.reading)});
                return scanned < 32;
            });
            std::sort(pool.begin(), pool.end(), [](const Entry &a, const Entry &b) {
                return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
            });
            size_t added = 0;
            for (auto &e : pool) {
                if (added >= 3u) break;
                if (push_unique(std::move(e.text), std::move(e.rdg), VIME_COMPLETION, e.cost, 6 + added))
                    ++added;
            }
        }
    }

    if (date) {
        static constexpr std::pair<std::string_view, int> rel_days[] = {
            {"きょう", 0}, {"ほんじつ", 0}, {"あした", 1}, {"あす", 1}, {"みょうにち", 1},
            {"あさって", 2}, {"きのう", -1}, {"さくじつ", -1}, {"おととい", -2}
        };
        for (auto [rdg, delta] : rel_days) {
            if (reading != rdg) continue;
            size_t dr = 2;
            for (auto &dt : date_texts(date, delta)) {
                push_unique(std::move(dt), reading, VIME_CALENDAR, 5000 + uint32_t(dr), dr);
                ++dr;
            }
            break;
        }
    }
    if (std::all_of(input.keys.begin(), input.keys.end(), japanese_digit)) {
        std::u32string wide, narrow, numerals;
        for (auto c : input.keys) {
            auto digit = c - (c >= U'０' ? U'０' : U'0');
            narrow += U'0' + digit;
            wide += U'０' + digit;
            numerals += U"〇一二三四五六七八九"[digit];
        }
        auto append = [&](std::string value, uint32_t flags) {
            auto rank = result.size();
            result.push_back({std::move(value), original, flags, uint32_t(rank), rank});
        };
        append(original, VIME_LITERAL);
        if (encode(wide) != original) append(encode(wide), VIME_LITERAL);
        if (encode(narrow) != original) append(encode(narrow), VIME_LITERAL);
        if (input.keys.size() <= 20) {
            append(encode(numerals), VIME_CALENDAR);
            for (auto &form : number_forms(input.keys))
                if (form != encode(numerals)) append(std::move(form), VIME_CALENDAR);
        }
    } else {
        size_t rank = 2;
        for (auto &unit : unit_forms(input.kana))
            result.push_back({std::move(unit), reading, VIME_CALENDAR, 5000, rank++});
        std::u32string katakana(input.kana);
        for (auto &c : katakana) if (c >= U'ぁ' && c <= U'ゖ') c += 0x60;
        const bool unspellable = !has_high_pinyin && input.keys.size() >= 2 &&
                                 std::all_of(input.keys.begin(), input.keys.end(),
                                             [](char32_t c) { return is_ascii_lower(c) || japanese_digit(c); }) &&
                                 romaji_cannot_spell(input.kana);
        if (!leaves_letters_in_kana(input.kana) && !unspellable &&
            std::any_of(input.kana.begin(), input.kana.end(), [](char32_t c) { return c >= 128; })) {
            push_unique(reading, reading, VIME_LITERAL, 14000, 6);
            push_unique(encode(katakana), reading, VIME_LITERAL, 15000, 7);
        }
        if (auto half = to_halfwidth_katakana(input.kana); !half.empty())
            result.push_back({std::move(half), reading, VIME_LITERAL, 16000, 8});
        for (auto &lp : deferred_low_pinyin)
            push_unique(std::move(lp.text), std::move(lp.reading), lp.flags, lp.cost, lp.rank);
        if (unspellable) {
            check_primary();
            const size_t base_rank = primary_whole ? 1u : 0u;
            push_unique(original, original, VIME_LITERAL, 12000, base_rank);
            if (!original.empty() && original[0] >= 'a' && original[0] <= 'z') {
                std::string cap(original);
                cap[0] -= 'a' - 'A';
                push_unique(std::move(cap), original, VIME_LITERAL, 12100, base_rank + 1);
            }
        } else if (options & VIME_MIXED_ENGLISH) {
            result.push_back({original, original, VIME_LITERAL, 18000, 9});
        }
        if (auto wide = to_fullwidth_ascii(input.keys); !wide.empty())
            result.push_back({std::move(wide), original, VIME_LITERAL, 19000, 10});
    }
    return result;
}

std::vector<JapaneseChoice> supplemental(const Dictionary &dict, const KanaInput &input,
                                         uint32_t options, uint32_t date) {
    return supplemental_impl(dict, input, options, date, false);
}

std::vector<JapaneseChoice> supplemental_prefix(const Dictionary &dict, const KanaInput &input,
                                                uint32_t consumed_keys, uint32_t options,
                                                uint32_t date, bool pinyin_context) {
    if (!consumed_keys || consumed_keys == input.keys.size())
        return supplemental_impl(dict, input, options, date, pinyin_context);
    KanaInput prefix;
    if (!slice_kana_input(input, consumed_keys, prefix)) return {};
    return supplemental_impl(dict, prefix, options, date, pinyin_context);
}

std::vector<std::pair<JapaneseChoice, uint32_t>> pinyin_prefix_choices(const Dictionary &dict,
                                                                       const KanaInput &input,
                                                                       uint32_t options,
                                                                       bool pinyin_context) {
    std::vector<std::pair<JapaneseChoice, uint32_t>> out;
    if (!(options & VIME_PINYIN_KANJI) || input.keys.size() < 4) return out;
    std::string normalized;
    normalized.reserve(input.keys.size());
    bool has_umlaut = false;
    for (char32_t c : input.keys) {
        if (c >= U'a' && c <= U'z') normalized += char(c);
        else if (c == U'ü' || c == U'Ü') { normalized += 'v'; has_umlaut = true; }
        else return out;
    }
    const bool strong_non_romaji = pinyin_context || has_umlaut || has_strong_pinyin_clue(normalized) ||
                                   leaves_letters_in_kana(input.kana);
    if (!strong_non_romaji && !romaji_cannot_spell(input.kana)) return out;
    for (size_t len = std::min(normalized.size() - 1, max_reading); len >= 2; --len) {
        auto prefix = std::string_view(normalized).substr(0, len);
        if (!strong_non_romaji && !has_pinyin_medial(prefix) && prefix.find("ian") == prefix.npos)
            continue;
        std::vector<JapaneseChoice> matches;
        dict.lookup(jpinyin, prefix, false, false, [&](const Word &word) {
            if (word.text.size() < 6) return true;
            if (std::any_of(matches.begin(), matches.end(), [&](const auto &m) { return m.text == word.text; }))
                return true;
            matches.push_back({std::string(word.text), std::string(word.reading), VIME_PINYIN_KANJI,
                               word.cost, matches.size()});
            return matches.size() < 4;
        });
        if (!matches.empty()) {
            std::sort(matches.begin(), matches.end(), [](const JapaneseChoice &a, const JapaneseChoice &b) {
                return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
            });
            for (auto &m : matches) out.emplace_back(std::move(m), uint32_t(len));
            break;
        }
    }
    return out;
}

namespace {
constexpr std::u32string_view kCorrectionSoundGroups[] = {
    U"かが", U"きぎ", U"くぐ", U"けげ", U"こご", U"さざ", U"しじ", U"すず", U"せぜ", U"そぞ",
    U"ただ", U"ちぢじ", U"つづず", U"てで", U"とど", U"はばぱ", U"ひびぴ", U"ふぶぷ",
    U"へべぺ", U"ほぼぽ", U"やゃ", U"ゆゅ", U"よょ", U"つっ"
};

bool is_aiueon(char32_t c) {
    return c == U'a' || c == U'i' || c == U'u' || c == U'e' || c == U'o' || c == U'n';
}

bool is_aiueoy(char32_t c) {
    return c == U'a' || c == U'i' || c == U'u' || c == U'e' || c == U'o' || c == U'y';
}

bool is_correction_digraph(char32_t a, char32_t b) {
    switch (a) {
    case U's': case U'c': case U't': case U'd': case U'w': return b == U'h' || (a == U't' && b == U's');
    case U'k': case U'g': return b == U'w';
    case U'x': case U'l': return b == U't' || b == U'w';
    default: return false;
    }
}

bool fits_roman_edit(char32_t letter, char32_t prev, char32_t next) {
    if (prev >= U'a' && prev <= U'z' && !is_aiueon(prev) && !is_aiueoy(letter) &&
        letter != prev && !is_correction_digraph(prev, letter))
        return false;
    if (is_aiueon(letter)) return true;
    if (!next) return false;
    return is_aiueoy(next) || next == letter || is_correction_digraph(letter, next);
}

const std::vector<std::vector<std::pair<char32_t, double>>> &qwerty_2d_neighbors() {
    static const auto table = [] {
        std::vector<std::pair<double, double>> pos(26, {-100.0, -100.0});
        struct Row { int y; std::string_view keys; double inset; };
        for (auto [y, keys, inset] : std::array<Row, 3>{{{0, "qwertyuiop", 0.0}, {1, "asdfghjkl", 0.5}, {2, "zxcvbnm", 1.4}}}) {
            for (size_t x = 0; x < keys.size(); ++x)
                pos[size_t(keys[x] - 'a')] = {double(x) + inset, double(y)};
        }
        std::vector<std::vector<std::pair<char32_t, double>>> out(26);
        for (int a = 0; a < 26; ++a) {
            for (int b = 0; b < 26; ++b) {
                if (a == b) continue;
                const double dist = std::hypot(pos[a].first - pos[b].first, pos[a].second - pos[b].second);
                if (dist > 0.0 && dist <= 1.25) out[a].emplace_back(char32_t(U'a' + b), dist);
            }
            std::sort(out[a].begin(), out[a].end(), [](const auto &lhs, const auto &rhs) {
                return lhs.second == rhs.second ? lhs.first < rhs.first : lhs.second < rhs.second;
            });
        }
        return out;
    }();
    return table;
}

double correction_sound_cost(char32_t from, char32_t to) {
    return (from == U'つ' && to == U'ず') ? 0.75 : 1.0;
}

struct CorrectionVariant {
    std::u32string kana;
    std::string reading;
    double error_cost = 0.0;
    uint32_t edit_count = 1;
    double priority = 0.0;
    size_t order = 0;
    std::string roman{};
    std::string kind{"phonetic"};
    uint32_t range_offset = 0;
    uint32_t range_length = 0;
    bool roman_unit = false;
};

struct CorrectionLexicalEntry {
    std::string text;
    uint32_t raw_cost;
    uint32_t boosted_cost;
    uint32_t left;
    uint32_t right;
    bool has_learned_boost;
};

struct CorrectionDpState {
    uint32_t raw_cost = 0;
    uint32_t boosted_cost = 0;
    uint32_t right = 0;
    bool has_learned_boost = false;
    std::string text;
};
} // namespace

std::vector<JapaneseCorrection> japanese_corrections(const Dictionary &dict, const KanaInput &input,
                                                     bool has_exact_lexical, double original_quality,
                                                     const Personal *store) {
    std::vector<JapaneseCorrection> results;
    if (input.kana.size() < 2 || input.kana.size() > 40 || input.keys.size() > 64) return results;
    if (std::all_of(input.keys.begin(), input.keys.end(), japanese_digit)) return results;
    for (char32_t c : input.keys) {
        if (c == U'ü' || c == U'Ü') return results;
    }
    size_t kana_count = 0;
    for (char32_t c : input.kana) {
        if (is_key(VIME_JA, c)) ++kana_count;
    }
    if (kana_count < 2) return results;
    for (size_t i = input.kana.size(); i > 0; --i) {
        const char32_t c = input.kana[i - 1];
        if (c >= 128) break;
        if (japanese_digit(c) || (is_ascii_letter(c) && c != U'l')) return results;
    }

    const std::string original_utf8 = encode(input.kana);
    const bool has_ascii_in_kana = std::any_of(input.kana.begin(), input.kana.end(),
                                               [](char32_t c) { return is_ascii_lower(c); });

    std::unordered_map<std::string, uint32_t> min_word_cost;
    auto best_cost_for = [&](const std::string &reading) -> uint32_t {
        if (auto it = min_word_cost.find(reading); it != min_word_cost.end()) return it->second;
        uint32_t best = UINT32_MAX;
        dict.lookup(VIME_JA, reading, false, false, [&](const Word &w) {
            if (w.cost < best) best = w.cost;
            return true;
        });
        if (store) {
            for (const auto &s : store->query(VIME_JA, reading)) {
                if (s.flags == VIME_LEARNED) {
                    const uint32_t count = s.cost < 1001 ? 1001u - s.cost : 1u;
                    const uint32_t boost = std::min<uint32_t>(4200u, 3000u + count * 400u);
                    const uint32_t base = best == UINT32_MAX ? 4200u : best;
                    const uint32_t effective = std::max<uint32_t>(best == UINT32_MAX ? 400u : 200u,
                                                                 base > boost ? base - boost : 200u);
                    if (effective < best) best = effective;
                } else if (s.flags == VIME_REGISTERED && best > 2200u) {
                    best = 2200u;
                }
            }
        }
        min_word_cost.emplace(reading, best);
        return best;
    };

    auto score_variant_priority = [&](const std::u32string &var_kana, const std::string &var_utf8,
                                      double error_cost) -> double {
        size_t lo = 0;
        while (lo < var_kana.size() && lo < input.kana.size() && var_kana[lo] == input.kana[lo]) ++lo;
        size_t hi_v = var_kana.size();
        size_t hi_o = input.kana.size();
        while (hi_v > lo && hi_o > lo && var_kana[hi_v - 1] == input.kana[hi_o - 1]) {
            --hi_v;
            --hi_o;
        }
        bool repairs_ascii = has_ascii_in_kana;
        if (has_ascii_in_kana) {
            repairs_ascii = false;
            for (size_t k = lo; k < hi_o; ++k) {
                if (is_ascii_lower(input.kana[k])) {
                    repairs_ascii = true;
                    break;
                }
            }
        }
        bool has_whole = false;
        double gain = -4.0;
        if (var_kana.size() <= 12) {
            const uint32_t wc = best_cost_for(var_utf8);
            if (wc != UINT32_MAX) {
                if (wc <= 6500u) has_whole = true;
                const uint32_t oc = (!has_ascii_in_kana && input.kana.size() <= 12) ? best_cost_for(original_utf8) : UINT32_MAX;
                const uint32_t unknown_base = std::min<uint32_t>(12000u, uint32_t(var_kana.size() * 3600u));
                const uint32_t baseline = oc == UINT32_MAX ? unknown_base : std::min<uint32_t>(oc, unknown_base);
                gain = std::max(gain, double(int64_t(baseline) - int64_t(wc)) / 500.0);
            }
        }
        const size_t min_start = lo > 3 ? lo - 3 : 0;
        const size_t max_end = std::min(var_kana.size(), std::max(lo + 1, hi_v) + 3);
        const std::ptrdiff_t orig_delta = std::ptrdiff_t(hi_o) - std::ptrdiff_t(hi_v);
        for (size_t start = min_start; start <= lo && start < var_kana.size(); ++start) {
            const size_t min_end = std::max(start + 2, hi_v > 0 ? hi_v : lo + 1);
            for (size_t end = min_end; end <= max_end && end - start <= 10; ++end) {
                const uint32_t sc = best_cost_for(encode(std::u32string_view(var_kana).substr(start, end - start)));
                if (sc == UINT32_MAX) continue;
                const std::ptrdiff_t oend_s = std::ptrdiff_t(end) + orig_delta;
                uint32_t oc = UINT32_MAX;
                if (!has_ascii_in_kana && oend_s > std::ptrdiff_t(start) && size_t(oend_s) <= input.kana.size()) {
                    const size_t olen = size_t(oend_s) - start;
                    if (olen <= 12)
                        oc = best_cost_for(encode(std::u32string_view(input.kana).substr(start, olen)));
                }
                const uint32_t unknown_base = std::min<uint32_t>(12000u, uint32_t((end - start) * 3200u));
                const uint32_t baseline = oc == UINT32_MAX ? unknown_base : std::min<uint32_t>(oc, unknown_base);
                gain = std::max(gain, double(int64_t(baseline) - int64_t(sc)) / 500.0);
            }
        }
        return error_cost - (repairs_ascii ? 0.5 : 0.0) - gain / 4.0 - (has_whole ? 3.0 : 0.0);
    };

    std::unordered_set<std::string> seen;
    seen.insert(original_utf8);
    std::vector<CorrectionVariant> variants;
    constexpr size_t max_variants = 768;

    auto push_kana_variant = [&](std::u32string var_kana, double error_cost, uint32_t edit_count,
                                 std::string roman = {}, std::string kind = "phonetic",
                                 uint32_t range_offset = 0, uint32_t range_length = 0,
                                 bool roman_unit = false) {
        if (variants.size() >= max_variants || var_kana.size() < 2 || var_kana.size() > 40) return;
        for (char32_t c : var_kana) {
            if (is_ascii_lower(c) || c < 32 || c == 127) return;
        }
        std::string utf8 = encode(var_kana);
        if (!seen.insert(utf8).second) return;
        const double prio = score_variant_priority(var_kana, utf8, error_cost);
        variants.push_back({std::move(var_kana), std::move(utf8), error_cost, edit_count, prio, variants.size(),
                            std::move(roman), std::move(kind), range_offset, range_length, roman_unit});
    };

    auto push_roman_variant = [&](std::u32string edited_keys, double error_cost, std::string kind,
                                  uint32_t range_offset, uint32_t range_length) {
        if (variants.size() >= max_variants) return;
        KanaInput cand;
        cand.keys = std::move(edited_keys);
        if (!transcribe(cand, true)) return;
        const std::string roman = encode(cand.keys);
        push_kana_variant(std::move(cand.kana), error_cost, 1, roman, std::move(kind),
                          range_offset, range_length, true);
    };

    // 1. Single-kana sound group substitutions (voicing, semi-voicing, small kana).
    if (!has_ascii_in_kana && input.kana.size() > 2) {
        std::u32string mutated = input.kana;
        for (size_t i = 0; i < input.kana.size(); ++i) {
            const char32_t old = input.kana[i];
            for (auto group : kCorrectionSoundGroups) {
                if (group.find(old) == std::u32string_view::npos) continue;
                for (char32_t next : group) {
                    if (next == old) continue;
                    mutated[i] = next;
                    push_kana_variant(mutated, correction_sound_cost(old, next), 1, {}, "phonetic",
                                      uint32_t(i), 1u, false);
                }
            }
            mutated[i] = old;
        }
    }

    // 2. Single-edit Roman variants (stray 'l', deletions, transpositions, 2D QWERTY neighbors, insertions).
    std::vector<size_t> roman_indices;
    roman_indices.reserve(input.keys.size());
    for (size_t i = 0; i < input.keys.size(); ++i) {
        if (input.keys[i] >= U'a' && input.keys[i] <= U'z') roman_indices.push_back(i);
    }
    if (roman_indices.size() >= 4) {
        std::vector<size_t> stray_l;
        for (size_t idx : roman_indices) {
            if (input.keys[idx] == U'l') stray_l.push_back(idx);
        }
        if (stray_l.size() > 1) {
            std::u32string edited = input.keys;
            for (size_t idx : stray_l) edited[idx] = U'ー';
            push_roman_variant(std::move(edited), 0.8 * double(stray_l.size()), "neighboringKey",
                               uint32_t(stray_l.front()), uint32_t(stray_l.back() - stray_l.front() + 1));
        }
        if (input.kana.size() > 2) {
            for (size_t i = 0; i < roman_indices.size(); ++i) {
                const size_t idx = roman_indices[i];
                const char32_t c = input.keys[idx];
                const bool repeated = (i > 0 && input.keys[roman_indices[i - 1]] == c) ||
                                      (i + 1 < roman_indices.size() && input.keys[roman_indices[i + 1]] == c);
                std::u32string del = input.keys;
                del.erase(idx, 1);
                push_roman_variant(std::move(del), repeated ? 0.7 : 1.5, "extraLetter", uint32_t(idx), 1u);
                if (i + 1 < roman_indices.size() && roman_indices[i + 1] == idx + 1 && input.keys[idx + 1] != c) {
                    std::u32string swapped = input.keys;
                    std::swap(swapped[idx], swapped[idx + 1]);
                    push_roman_variant(std::move(swapped), 1.05, "transposition", uint32_t(idx), 2u);
                }
            }
        }
        auto key_at = [&](size_t pos) -> char32_t {
            if (pos >= input.keys.size()) return 0;
            const char32_t c = input.keys[pos];
            return (c >= U'a' && c <= U'z') ? c : 0;
        };
        const auto &neighbors = qwerty_2d_neighbors();
        for (size_t idx : roman_indices) {
            const char32_t c = input.keys[idx];
            if (c == U'l') {
                std::u32string rep = input.keys;
                rep[idx] = U'ー';
                push_roman_variant(std::move(rep), 0.8, "neighboringKey", uint32_t(idx), 1u);
            }
            const char32_t prev = idx > 0 ? key_at(idx - 1) : 0;
            const char32_t next = key_at(idx + 1);
            const bool c_vowel = is_aiueon(c) && c != U'n';
            for (auto [alt, dist] : neighbors[size_t(c - U'a')]) {
                if (!fits_roman_edit(alt, prev, next)) continue;
                std::u32string rep = input.keys;
                rep[idx] = alt;
                const bool both_vowels = c_vowel && is_aiueon(alt) && alt != U'n';
                push_roman_variant(std::move(rep), dist + (both_vowels ? -0.1 : 0.1), "neighboringKey",
                                   uint32_t(idx), 1u);
            }
        }
        if (input.kana.size() > 2) {
            std::vector<size_t> points = roman_indices;
            points.push_back(roman_indices.back() + 1);
            constexpr std::u32string_view alphabet = U"aiueokstnhmyrwgzdbpfvcjqlx";
            for (char32_t ins : alphabet) {
                const bool is_vowel = is_aiueon(ins) && ins != U'n';
                const double cost = is_vowel ? 1.15 : 1.6;
                for (size_t pt : points) {
                    const char32_t prev = pt > 0 ? key_at(pt - 1) : 0;
                    const char32_t next = key_at(pt);
                    if (!fits_roman_edit(ins, prev, next)) continue;
                    std::u32string added = input.keys;
                    added.insert(pt, 1, ins);
                    push_roman_variant(std::move(added), cost, "missingLetter", uint32_t(pt), 0u);
                }
            }
        }
    }

    // 3. Disjoint two-edit phonetic pairs, keeping the top 32 by dictionary priority.
    if (!has_ascii_in_kana && input.kana.size() >= 3 && input.kana.size() <= 40) {
        std::vector<std::pair<size_t, std::u32string>> sites;
        for (size_t i = 0; i < input.kana.size(); ++i) {
            std::u32string alts;
            const char32_t old = input.kana[i];
            for (auto group : kCorrectionSoundGroups) {
                if (group.find(old) == std::u32string_view::npos) continue;
                for (char32_t alt : group) {
                    if (alt != old && alts.find(alt) == std::u32string::npos) alts.push_back(alt);
                }
            }
            if (!alts.empty()) sites.emplace_back(i, std::move(alts));
        }
        std::vector<CorrectionVariant> pair_beam;
        constexpr size_t max_pairs = 32;
        std::u32string paired = input.kana;
        for (size_t a = 0; a + 1 < sites.size(); ++a) {
            const size_t i = sites[a].first;
            for (size_t b = a + 1; b < sites.size(); ++b) {
                const size_t j = sites[b].first;
                if (j - i > 7) break;
                for (char32_t ca : sites[a].second) {
                    for (char32_t cb : sites[b].second) {
                        paired[i] = ca;
                        paired[j] = cb;
                        std::string utf8 = encode(paired);
                        if (seen.contains(utf8)) continue;
                        const double cost = correction_sound_cost(input.kana[i], ca) +
                                            correction_sound_cost(input.kana[j], cb) + 0.5;
                        const double prio = score_variant_priority(paired, utf8, cost);
                        auto insert_at = std::lower_bound(pair_beam.begin(), pair_beam.end(), prio,
                                                          [](const CorrectionVariant &v, double p) {
                            return v.priority < p;
                        });
                        if (size_t(insert_at - pair_beam.begin()) < max_pairs) {
                            pair_beam.insert(insert_at, {paired, std::move(utf8), cost, 2, prio, 0, {},
                                                         "phonetic", uint32_t(i), uint32_t(j - i + 1), false});
                            if (pair_beam.size() > max_pairs) pair_beam.pop_back();
                        }
                    }
                }
                paired[i] = input.kana[i];
                paired[j] = input.kana[j];
            }
        }
        for (auto &pv : pair_beam) {
            if (!seen.insert(pv.reading).second) continue;
            pv.order = variants.size();
            variants.push_back(std::move(pv));
        }
    }

    if (variants.empty()) return results;
    std::sort(variants.begin(), variants.end(), [](const CorrectionVariant &a, const CorrectionVariant &b) {
        return std::tie(a.priority, a.order) < std::tie(b.priority, b.order);
    });

    auto run_mini_viterbi = [&](const std::u32string &seq) -> std::vector<CorrectionDpState> {
        const size_t M = seq.size();
        std::vector<std::vector<CorrectionDpState>> dp(M + 1);
        dp[0].push_back({0, 0, 0, false, {}});
        constexpr size_t dp_width = 16;

        for (size_t end = 1; end <= M; ++end) {
            const size_t min_start = end > 16 ? end - 16 : 0;
            for (size_t start = end; start > min_start; --start) {
                const auto &prefixes = dp[start - 1];
                if (prefixes.empty()) continue;
                const auto span = std::u32string_view(seq).substr(start - 1, end - start + 1);
                const std::string sub = encode(span);

                std::vector<CorrectionLexicalEntry> entries;
                std::unordered_map<std::string, std::pair<uint32_t, bool>> learned_counts;
                std::unordered_map<std::string, bool> registered_texts;
                if (store) {
                    for (const auto &s : store->query(VIME_JA, sub)) {
                        if (s.flags == VIME_LEARNED) {
                            const uint32_t count = s.cost < 1001 ? 1001u - s.cost : 1u;
                            auto &slot = learned_counts[s.text];
                            slot.first = std::max(slot.first, count);
                        } else if (s.flags == VIME_REGISTERED) {
                            registered_texts[s.text] = false;
                        }
                    }
                }
                dict.lookup(VIME_JA, sub, false, false, [&](const Word &word) {
                    uint32_t boosted = word.cost;
                    bool learned_hit = false;
                    if (auto lit = learned_counts.find(std::string(word.text)); lit != learned_counts.end()) {
                        lit->second.second = true;
                        const uint32_t boost = std::min<uint32_t>(4200u, 3000u + lit->second.first * 400u);
                        boosted = std::max<uint32_t>(200u, word.cost > boost ? word.cost - boost : 200u);
                        learned_hit = true;
                    }
                    if (auto rit = registered_texts.find(std::string(word.text)); rit != registered_texts.end())
                        rit->second = true;
                    entries.push_back({std::string(word.text), word.cost, boosted, word.left(), word.right(),
                                       learned_hit});
                    return true;
                });
                for (const auto &[learned_text, info] : learned_counts) {
                    if (info.second) continue;
                    const uint32_t boost = std::min<uint32_t>(4200u, 3000u + info.first * 400u);
                    const uint32_t bcost = std::max<uint32_t>(400u, 4200u > boost ? 4200u - boost : 400u);
                    entries.push_back({learned_text, 3000u, bcost, 0, 0, true});
                }
                for (const auto &[reg_text, already] : registered_texts) {
                    if (!already) entries.push_back({reg_text, 2500u, 2500u, 0, 0, false});
                }
                if (entries.empty()) {
                    const bool single_bridge = end == start &&
                        (japanese_symbol(seq[start - 1]) || japanese_digit(seq[start - 1]) ||
                         (seq[start - 1] >= U'A' && seq[start - 1] <= U'Z'));
                    const bool upper_run = end > start && std::all_of(span.begin(), span.end(), [](char32_t ch) {
                        return ch >= U'A' && ch <= U'Z';
                    });
                    if (single_bridge || upper_run) entries.push_back({sub, 500u, 500u, 0, 0, false});
                }
                for (const auto &e : entries) {
                    for (const auto &pref : prefixes) {
                        const uint32_t trans = dict.transition(pref.right, e.left);
                        const uint32_t raw_cost = pref.raw_cost + e.raw_cost + trans;
                        const uint32_t boosted_cost = pref.boosted_cost + e.boosted_cost + trans;
                        auto &states = dp[end];
                        if (states.size() == dp_width && states.back().boosted_cost < boosted_cost) continue;
                        CorrectionDpState next{raw_cost, boosted_cost, e.right,
                                               pref.has_learned_boost || e.has_learned_boost,
                                               pref.text + e.text};
                        auto same = std::find_if(states.begin(), states.end(), [&](const CorrectionDpState &s) {
                            return s.text == next.text && s.right == next.right;
                        });
                        if (same != states.end()) {
                            if (same->boosted_cost <= boosted_cost) continue;
                            states.erase(same);
                        }
                        auto pos = std::lower_bound(states.begin(), states.end(), next,
                                                    [](const CorrectionDpState &a, const CorrectionDpState &b) {
                            return std::tie(a.boosted_cost, a.text) < std::tie(b.boosted_cost, b.text);
                        });
                        states.insert(pos, std::move(next));
                        if (states.size() > dp_width) states.pop_back();
                    }
                }
            }
        }
        std::vector<CorrectionDpState> finished = std::move(dp[M]);
        for (auto &st : finished) {
            const uint32_t eos = dict.transition(st.right, 0);
            st.raw_cost += eos;
            st.boosted_cost += eos;
        }
        std::stable_sort(finished.begin(), finished.end(),
                         [](const CorrectionDpState &a, const CorrectionDpState &b) {
            return std::tie(a.boosted_cost, a.text) < std::tie(b.boosted_cost, b.text);
        });
        return finished;
    };

    const double orig_norm = double(std::max<size_t>(3, input.kana.size()));
    if (!has_ascii_in_kana && std::any_of(input.kana.begin(), input.kana.end(), [](char32_t c) {
            return japanese_digit(c) || japanese_symbol(c) || (c >= U'A' && c <= U'Z');
        })) {
        auto orig_fin = run_mini_viterbi(input.kana);
        if (!orig_fin.empty()) {
            const double orig_dp_q = (-double(orig_fin.front().raw_cost) / 500.0) / orig_norm;
            original_quality = std::max(original_quality, orig_dp_q);
            if (orig_dp_q > -4.5) has_exact_lexical = true;
        }
    }

    // 4. Mini-Viterbi verification over top ranked variants (no fallback segments allowed).
    struct Admitted {
        double score;
        std::string text;
        std::string reading;
        uint32_t cost;
        bool leads;
        JapaneseCorrectionMeta meta;
    };
    std::vector<Admitted> admitted;
    std::unordered_set<std::string> admitted_readings;
    size_t remaining_after_admission = 3;

    for (size_t q = 0; q < variants.size() && q < 24; ++q) {
        if (admitted_readings.size() >= 2) break;
        if (!admitted_readings.empty()) {
            if (remaining_after_admission == 0) break;
            --remaining_after_admission;
        }
        const auto &v = variants[q];
        const size_t M = v.kana.size();
        auto finished = run_mini_viterbi(v.kana);
        if (finished.empty()) continue;

        const double len_norm = double(std::max<size_t>(3, M));
        const double margin = ((input.kana.size() == 2 ? 4.0 : 2.0) +
                               double(v.edit_count - 1) * 2.0) / orig_norm;
        const size_t check_top = std::min<size_t>(3, finished.size());
        for (size_t k = 0; k < check_top; ++k) {
            const auto &cand = finished[k];
            const double cand_quality = (-double(cand.boosted_cost) / 500.0) / len_norm;
            const double base_quality = (-double(cand.raw_cost) / 500.0) / len_norm;
            const double score = cand_quality - v.error_cost * 3.6 / len_norm;
            if (cand_quality > -5.0 && score > original_quality + margin) {
                const bool leads = (!has_exact_lexical) ||
                                   (cand.has_learned_boost && base_quality > original_quality + 1.0 &&
                                    score > original_quality + 2.0);
                admitted.push_back({score, cand.text, v.reading, cand.boosted_cost, leads,
                                    {v.reading, v.roman, v.kind, v.range_offset, v.range_length,
                                     v.roman_unit, v.error_cost}});
                admitted_readings.insert(v.reading);
            }
        }
    }

    std::sort(admitted.begin(), admitted.end(), [](const Admitted &a, const Admitted &b) {
        if (a.leads != b.leads) return a.leads > b.leads;
        if (a.score != b.score) return a.score > b.score;
        return a.text < b.text;
    });

    std::unordered_set<std::string> emitted_text;
    std::unordered_set<std::string> emitted_readings;
    for (auto &a : admitted) {
        if (results.size() >= 4) break;
        if (!emitted_readings.contains(a.reading) && emitted_readings.size() >= 2) continue;
        emitted_readings.insert(a.reading);
        if (emitted_text.insert(a.text).second)
            results.push_back({a.text, a.reading, a.cost, a.leads, a.meta});
        if (results.size() >= 4) break;
        if (a.text != a.reading && emitted_text.insert(a.reading).second)
            results.push_back({a.reading, a.reading, a.cost + 2000u, false, a.meta});
    }
    return results;
}
} // namespace vime
