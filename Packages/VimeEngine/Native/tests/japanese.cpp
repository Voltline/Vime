#include "japanese.hpp"
#include "kana.hpp"
#include "presentation.hpp"
#include "vime/vime.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <string_view>
#include <vector>

using namespace std::literals;

#define CHECK(cond)                                                                                \
    do {                                                                                           \
        if (!(cond)) {                                                                             \
            std::fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);                   \
            std::exit(1);                                                                          \
        }                                                                                          \
    } while (0)

namespace {
void type(vime_session *s, std::string_view text) {
    CHECK(vime_type(s, text.data(), text.size()) == VIME_OK);
}

vime_candidate get(vime_session *s, uint32_t index = 0) {
    vime_candidate c{};
    CHECK(vime_candidate_at(s, index, &c) == VIME_OK);
    return c;
}

std::vector<std::string> candidates_of(vime_session *s, uint32_t limit = 32) {
    std::vector<std::string> out;
    const uint32_t n = std::min(vime_candidate_count(s), limit);
    for (uint32_t i = 0; i < n; ++i) out.emplace_back(get(s, i).text);
    return out;
}

bool has_candidate(vime_session *s, std::string_view text, uint32_t limit = 32) {
    auto items = candidates_of(s, limit);
    return std::find(items.begin(), items.end(), text) != items.end();
}

bool has_choice(const std::vector<vime::JapaneseChoice> &choices, std::string_view text) {
    return std::any_of(choices.begin(), choices.end(), [&](const auto &c) { return c.text == text; });
}

vime::KanaInput parse_romaji(std::string_view text) {
    vime::KanaInput in;
    CHECK(vime::decode(text, in.keys));
    CHECK(vime::transcribe(in, true));
    return in;
}

void test_romaji_and_kana_transcribe() {
    for (auto [raw, expected] : std::vector<std::pair<std::string_view, std::string_view>>{
             {"vya", "ゔゃ"}, {"vyi", "ゔぃ"}, {"vyu", "ゔゅ"}, {"vye", "ゔぇ"}, {"vyo", "ゔょ"},
             {"fya", "ふゃ"}, {"fyi", "ふぃ"}, {"fyu", "ふゅ"}, {"fye", "ふぇ"}, {"fyo", "ふょ"},
             {"wyi", "ゐ"}, {"wye", "ゑ"}, {"wu", "う"},
             {"qu", "くぅ"}, {"hwa", "ふぁ"}, {"hwi", "ふぃ"}, {"hwe", "ふぇ"}, {"hwo", "ふぉ"}, {"yya", "っや"},
             {"12:30", "12:30"}, {"50%", "50%"}, {"3/14", "3/14"},
             {"kan'i", "かんい"}, {"kann'i", "かん'い"}, {"shin'you", "しんよう"}, {"be-to-benn", "べーとーべん"},
             {"kanna", "かんあ"}, {"rennai", "れんあい"}, {"konna", "こんあ"}, {"kannya", "かんや"}, {"gennyu", "げんゆ"},
             {"konnichiha", "こんいちは"}, {"konnnichiha", "こんにちは"},
             {"sonnna", "そんな"}, {"tennanhantenn", "てんあんはんてん"}, {"tennannhantenn", "てんあんはんてん"}}) {
        auto in = parse_romaji(raw);
        CHECK(in.display == expected);
        CHECK(vime::encode(in.kana) == expected);
    }

    // Trailing single n keeps "n" in preedit display while kana holds ん.
    auto pending = parse_romaji("be-to-ben");
    CHECK(pending.display == "べーとーべn");
    CHECK(vime::encode(pending.kana) == "べーとーべん");

    // ü is accepted in romaji mode for pinyin kanji lookup, rejected in pure kana mode.
    vime::KanaInput umlaut;
    CHECK(vime::decode("lüxing", umlaut.keys));
    CHECK(vime::transcribe(umlaut, true));
    vime::KanaInput umlaut_kana;
    CHECK(vime::decode("lüxing", umlaut_kana.keys));
    CHECK(!vime::transcribe(umlaut_kana, false));

    // Non-n apostrophe and Japanese punctuation stay literal in romaji/kana.
    for (auto [raw, expected] : std::vector<std::pair<std::string_view, std::string_view>>{
             {"ka'", "か'"}, {"niho'n", "にほ'n"}, {"hai，", "はい，"}, {"sou、", "そう、"}}) {
        auto punct = parse_romaji(raw);
        CHECK(punct.display == expected);
    }

    // Invalid ASCII symbols outside allowed set remain rejected.
    vime::KanaInput bad;
    CHECK(vime::decode("niho!n", bad.keys));
    CHECK(!vime::transcribe(bad, true));
}

void test_kana_pad() {
    using vime::KanaPad;
    CHECK(KanaPad::punctuation == U"、。？！…");
    CHECK(KanaPad::toggle_interval == std::chrono::milliseconds(1000));
    CHECK(KanaPad::next(0, U'あ') == U'い');
    CHECK(KanaPad::next(0, U'ぉ') == U'あ');
    CHECK(KanaPad::next(3, U'と') == U'っ');
    CHECK(KanaPad::next(9, U'ー') == U'わ');
    CHECK(KanaPad::next(-1, U'あ') == 0);
    CHECK(KanaPad::next(10, U'あ') == 0);

    CHECK(KanaPad::previous(U'い') == U'あ');
    CHECK(KanaPad::previous(U'あ') == U'ぉ');
    CHECK(KanaPad::previous(U'っ') == U'と');
    CHECK(KanaPad::previous(U'が') == 0);

    CHECK(KanaPad::modified(U'は') == U'ば');
    CHECK(KanaPad::modified(U'ば') == U'ぱ');
    CHECK(KanaPad::modified(U'ぱ') == U'は');
    CHECK(KanaPad::modified(U'つ') == U'っ');
    CHECK(KanaPad::modified(U'っ') == U'づ');
    CHECK(KanaPad::modified(U'づ') == U'つ');
    CHECK(KanaPad::modified(U'う') == U'ぅ');
    CHECK(KanaPad::modified(U'ぅ') == U'ゔ');
    CHECK(KanaPad::modified(U'ゔ') == U'う');
    CHECK(KanaPad::modified(U'な') == 0);
}

void test_width_and_numbers() {
    CHECK(vime::to_halfwidth_katakana(U"がっこう") == "ｶﾞｯｺｳ");
    CHECK(vime::to_halfwidth_katakana(U"べーとーべん") == "ﾍﾞｰﾄｰﾍﾞﾝ");
    CHECK(vime::to_halfwidth_katakana(U"ゔぁ") == "ｳﾞｧ");
    CHECK(vime::to_halfwidth_katakana(U"ぱぴぷぺぽ") == "ﾊﾟﾋﾟﾌﾟﾍﾟﾎﾟ");
    CHECK(vime::to_halfwidth_katakana(U"5きろ") == "5ｷﾛ");
    CHECK(vime::to_halfwidth_katakana(U"なにm").empty());
    CHECK(vime::to_halfwidth_katakana(U"12345").empty());
    CHECK(vime::to_halfwidth_katakana(U"").empty());

    CHECK(vime::to_fullwidth_ascii(U"abc123") == "ａｂｃ１２３");
    CHECK(vime::to_fullwidth_ascii(U"GitHub") == "ＧｉｔＨｕｂ");
    CHECK(vime::to_fullwidth_ascii(U"be-to-ben") == "ｂｅ－ｔｏ－ｂｅｎ");
    CHECK(vime::to_fullwidth_ascii(U"---").empty());
    CHECK(vime::to_fullwidth_ascii(U"あa").empty());

    auto zero = vime::number_forms(U"0");
    CHECK(zero.size() == 2 && zero[0] == "〇" && zero[1] == "零");
    auto leading_zero = vime::number_forms(U"007");
    CHECK(leading_zero.size() == 1 && leading_zero[0] == "〇〇七");
    auto n123 = vime::number_forms(U"123");
    CHECK(n123.size() == 3 && n123[0] == "百二十三" && n123[1] == "一二三" && n123[2] == "壱百弐拾参");
    auto n10005 = vime::number_forms(U"10005");
    CHECK(!n10005.empty() && n10005[0] == "一万五");
    CHECK(vime::number_forms(U"123456789012345678901").empty());

    CHECK(vime::valid_date(20240229));
    CHECK(!vime::valid_date(20230229));
    CHECK(vime::valid_date(20261214));
    CHECK(!vime::valid_date(20261301));
}

void test_n_alternatives() {
    auto has_alt = [](std::string_view raw, std::u32string_view expected) {
        auto in = parse_romaji(raw);
        auto alts = vime::n_reading_alternatives(in);
        return std::find(alts.begin(), alts.end(), expected) != alts.end();
    };
    CHECK(has_alt("renai", U"れんあい"));
    CHECK(has_alt("renai", U"れんない"));
    CHECK(has_alt("rennai", U"れんない"));
    CHECK(has_alt("konichiha", U"こんにちは"));
    CHECK(has_alt("konichiha", U"こんいちは"));
    CHECK(has_alt("konnichiha", U"こんにちは"));
    CHECK(has_alt("konna", U"こんな"));
    CHECK(vime::n_reading_alternatives(parse_romaji("kan'i")).empty());
}

void test_demo_session_and_prefix(const char *demo_path) {
    vime::Dictionary raw_dict;
    CHECK(raw_dict.map_file(demo_path, nullptr));

    // Pre-Reiwa era dates in supplemental date choices.
    vime::KanaInput kyou_era = parse_romaji("kyou");
    auto era_choices = vime::supplemental(raw_dict, kyou_era, 0, 19950101);
    CHECK(has_choice(era_choices, "平成7年1月1日"));
    era_choices = vime::supplemental(raw_dict, kyou_era, 0, 19880108);
    CHECK(has_choice(era_choices, "昭和63年1月8日"));

    // Scoped prefix slicing and supplemental_prefix.
    auto kyouha = parse_romaji("kyouha");
    vime::KanaInput sliced;
    CHECK(!vime::slice_kana_input(kyouha, 1, sliced));
    CHECK(!vime::slice_kana_input(kyouha, 2, sliced));
    CHECK(vime::slice_kana_input(kyouha, 4, sliced));
    CHECK(sliced.display == "きょう");
    auto kyou_extra = vime::supplemental_prefix(raw_dict, kyouha, 4, VIME_MIXED_ENGLISH, 20261214);
    CHECK(has_choice(kyou_extra, "2026年12月14日"));
    CHECK(has_choice(kyou_extra, "2026/12/14"));
    CHECK(has_choice(kyou_extra, "キョウ"));
    CHECK(has_choice(kyou_extra, "ｷｮｳ"));

    auto kirode = parse_romaji("5kirode");
    auto kiro_extra = vime::supplemental_prefix(raw_dict, kirode, 5, VIME_MIXED_ENGLISH, 0);
    CHECK(has_choice(kiro_extra, "5km"));
    CHECK(has_choice(kiro_extra, "5kg"));

    auto gakkoudesu = parse_romaji("gakkoudesu");
    auto gakkou_extra = vime::supplemental_prefix(raw_dict, gakkoudesu, 6, VIME_MIXED_ENGLISH, 0);
    CHECK(has_choice(gakkou_extra, "がっこう"));
    CHECK(has_choice(gakkou_extra, "ガッコウ"));
    CHECK(has_choice(gakkou_extra, "ｶﾞｯｺｳ"));

    auto kani = parse_romaji("kan'i");
    CHECK(!vime::slice_kana_input(kani, 3, sliced));
    CHECK(vime::slice_kana_input(kani, 4, sliced));
    CHECK(sliced.display == "かん");

    // Session-level checks on demo.vdict.
    vime_dictionary *d = nullptr;
    CHECK(vime_dictionary_map(demo_path, &d) == VIME_OK);
    vime_session *s = nullptr;
    CHECK(vime_session_create(d, VIME_ROMAJI, &s) == VIME_OK);
    CHECK(vime_set_options(s, VIME_PINYIN_KANJI | VIME_MIXED_ENGLISH) == VIME_OK);

    // Exercise the public selection path, including the remaining kana and undo.
    CHECK(vime_set_date(s, 20261214) == VIME_OK);
    auto scoped = [&](const char *keys, uint32_t count, const char *choice, const char *suffix) {
        type(s, keys);
        const std::string before = vime_preedit(s);
        auto all = candidates_of(s);
        CHECK(vime_set_range(s, count) == VIME_OK);
        auto items = candidates_of(s);
        auto it = std::find(items.begin(), items.end(), choice);
        CHECK(it != items.end());
        const auto picked = get(s, uint32_t(it - items.begin()));
        CHECK(picked.consumed == count);
        CHECK(vime_set_range(s, count) == VIME_OK && get(s).revision == picked.revision);
        const char *out = nullptr;
        CHECK(vime_select(s, picked.revision, picked.index, &out) == VIME_OK);
        CHECK(std::string_view(out) == choice && std::string_view(vime_preedit(s)) == suffix);
        CHECK(vime_restore(s, picked.revision, choice) == VIME_OK);
        CHECK(vime_preedit(s) == before && candidates_of(s) == items);
        auto stale = get(s);
        CHECK(vime_set_range(s, 0) == VIME_OK && candidates_of(s) == all);
        CHECK(vime_select(s, stale.revision, 0, &out) == VIME_STALE);
        vime_reset(s);
    };
    scoped("kyouha", 4, "2026/12/14", "は");
    scoped("kyouha", 4, "ｷｮｳ", "は");
    scoped("5kirode", 5, "5km", "で");
    scoped("gakkoudesu", 6, "ガッコウ", "です");
    vime_session_destroy(s);
    CHECK(vime_session_create(d, VIME_JA, &s) == VIME_OK);
    CHECK(vime_set_date(s, 20261214) == VIME_OK);
    scoped("きょうは", 3, "2026年12月14日", "は");
    vime_session_destroy(s);
    CHECK(vime_session_create(d, VIME_ROMAJI, &s) == VIME_OK);
    CHECK(vime_set_options(s, VIME_PINYIN_KANJI | VIME_MIXED_ENGLISH) == VIME_OK);

    // Half-width katakana without disturbing #0.
    type(s, "gakkou");
    CHECK(std::string_view(get(s, 0).text) == "学校");
    CHECK(has_candidate(s, "ｶﾞｯｺｳ"));
    vime_reset(s);

    // n-alternative in session + restore roundtrip.
    type(s, "konichiha");
    CHECK(std::string_view(vime_preedit(s)) == "こにちは");
    auto first = get(s, 0);
    CHECK(std::string_view(first.text) == "こんにちは");
    const char *committed = nullptr;
    CHECK(vime_select(s, first.revision, 0, &committed) == VIME_OK);
    CHECK(std::string_view(committed) == "こんにちは");
    CHECK(vime_restore(s, first.revision, committed) == VIME_OK);
    CHECK(std::string_view(vime_preedit(s)) == "こにちは");
    vime_reset(s);

    // Trailing unfinished consonant prediction.
    type(s, "gakk");
    CHECK(std::string_view(vime_preedit(s)) == "がっk");
    CHECK(has_candidate(s, "学校", 4));
    vime_reset(s);

    // Full-width ASCII variants.
    type(s, "abc123");
    CHECK(has_candidate(s, "ａｂｃ１２３"));
    vime_reset(s);
    type(s, "GitHub");
    CHECK(has_candidate(s, "ＧｉｔＨｕｂ"));
    vime_reset(s);

    // Pinyin stem + particle on demo.vdict.
    type(s, "tushuguanno");
    CHECK(std::string_view(get(s, 0).text) == "図書館の");
    vime_reset(s);

    vime_session_destroy(s);
    vime_dictionary_close(d);
}

void test_full_dictionary(const char *dict_path, const char *cache_dir) {
    vime_dictionary *d = nullptr;
    CHECK(vime_dictionary_map_cached(dict_path, cache_dir, &d) == VIME_OK);
    vime_session *s = nullptr;
    CHECK(vime_session_create(d, VIME_ROMAJI, &s) == VIME_OK);
    CHECK(vime_set_options(s, VIME_PINYIN_KANJI | VIME_MIXED_ENGLISH) == VIME_OK);

    // 1. n-reading alternatives (preedit stays literal, expected candidates offered).
    for (auto [raw, preedit, expected, must_be_first] :
         std::vector<std::tuple<std::string_view, std::string_view, std::string_view, bool>>{
             {"renai", "れない", "恋愛", false},
             {"rennai", "れんあい", "恋愛", true},
             {"konna", "こんあ", "こんな", true},
             {"konichiha", "こにちは", "こんにちは", true},
             {"konnichiha", "こんいちは", "こんにちは", true},
             {"konnnichiha", "こんにちは", "こんにちは", true},
             {"shinyou", "しにょう", "信用", false}}) {
        vime_reset(s);
        type(s, raw);
        CHECK(std::string_view(vime_preedit(s)) == preedit);
        CHECK(has_candidate(s, expected, 8));
        if (must_be_first) CHECK(std::string_view(get(s, 0).text) == expected);
    }

    // 2. Pinyin kanji lookup: ü, incomplete prefix, mixed pinyin+romaji, romaji+pinyin, compound.
    for (auto [raw, expected, max_rank] :
         std::vector<std::tuple<std::string_view, std::string_view, uint32_t>>{
             {"lüxing", "旅行", 1},
             {"lvxing", "旅行", 1},
             {"jiancha", "検査", 1},
             {"jianch", "検査", 1},
             {"jiansatsu", "検察", 1},
             {"jiansatu", "検察", 1},
             {"kencha", "検察", 5},
             {"tianhata", "田畑", 1},
             {"tushuguanno", "図書館の", 1},
             {"xuexisuru", "学習する", 1},
             {"jingjiwenti", "経済問題", 3}}) {
        vime_reset(s);
        type(s, raw);
        CHECK(has_candidate(s, expected, max_rank));
    }

    // 3. Romaji conflict guard: pure Japanese must never get pinyin intrusion at the top.
    for (auto [raw, expected_top] : std::vector<std::pair<std::string_view, std::string_view>>{
             {"yama", "山"}, {"deshou", "でしょう"}, {"hana", "花"}}) {
        vime_reset(s);
        type(s, raw);
        CHECK(std::string_view(get(s, 0).text) == expected_top);
        CHECK((vime_candidate_flags(s, get(s, 0).revision, 0) & VIME_PINYIN_KANJI) == 0);
    }
    // OrthographyPreferences weights favor kana "すし" above "寿司" while keeping "寿司" near the top.
    vime_reset(s);
    type(s, "sushi");
    CHECK(std::string_view(get(s, 0).text) == "すし");
    CHECK(has_candidate(s, "寿司", 5));
    CHECK((vime_candidate_flags(s, get(s, 0).revision, 0) & VIME_PINYIN_KANJI) == 0);
    vime_reset(s);
    type(s, "hashi");
    CHECK(has_candidate(s, "橋", 3));
    CHECK((vime_candidate_flags(s, get(s, 0).revision, 0) & VIME_PINYIN_KANJI) == 0);

    // 4. Width candidates & unfinished trailing consonant prediction.
    vime_reset(s);
    type(s, "be-to-ben");
    CHECK(std::string_view(vime_preedit(s)) == "べーとーべn");
    CHECK(has_candidate(s, "ﾍﾞｰﾄｰﾍﾞﾝ", 16));
    for (const auto &c : candidates_of(s, 16))
        CHECK(!(c.find("ﾍﾞ") != c.npos && c.find('n') != c.npos));

    for (auto [raw, preedit, expected] :
         std::vector<std::tuple<std::string_view, std::string_view, std::string_view>>{
             {"nanim", "なにm", "何者"},
             {"gakk", "がっk", "学校"},
             {"arigat", "ありがt", "ありがとう"},
             {"konnnichih", "こんにちh", "こんにちは"}}) {
        vime_reset(s);
        type(s, raw);
        CHECK(std::string_view(vime_preedit(s)) == preedit);
        CHECK(has_candidate(s, expected, 4));
        CHECK((vime_candidate_flags(s, get(s, 0).revision, 0) & VIME_COMPLETION) != 0);
    }
    vime_reset(s);
    type(s, "konnichih");
    CHECK(std::string_view(vime_preedit(s)) == "こんいちh");
    vime_reset(s);
    type(s, "toukyout");
    CHECK(std::string_view(vime_preedit(s)) == "とうきょうt");
    CHECK((vime_candidate_flags(s, get(s, 0).revision, 0) & VIME_COMPLETION) != 0);
    {
        // Group 2 (ja-19): trailing consonant does not trigger mixed-English "ut",
        // and settled live prefix preserves "東京t".
        const uint32_t n = vime_candidate_count(s);
        for (uint32_t i = 0; i < n; ++i) {
            auto c = get(s, i);
            CHECK((vime_candidate_flags(s, c.revision, i) & VIME_MIXED_ENGLISH) == 0);
            CHECK(std::string_view(c.text) != "当虚ut");
        }
        CHECK(vime::japanese_settled_live_prefix(s) == "東京t");
    }

    // Group 1 (jseg-04, jseg-08): tennanhantenn keeps んあ split, offers single-word prefix 天 un-ranged,
    // filters multi-word intermediate 天安 until ranged to てんあん (6 keys), and preserves raw hantenn remainder.
    vime_reset(s);
    type(s, "tennanhantenn");
    CHECK(std::string_view(vime_preedit(s)) == "てんあんはんてん");
    CHECK(has_candidate(s, "天", 512));
    CHECK(!has_candidate(s, "天安", 512));
    CHECK(vime_set_range(s, 6) == VIME_OK);
    CHECK(has_candidate(s, "天安", 64));
    {
        const uint32_t n = vime_candidate_count(s);
        bool picked = false;
        for (uint32_t i = 0; i < n; ++i) {
            auto c = get(s, i);
            if (std::string_view(c.text) == "天安") {
                const char *commit = nullptr;
                CHECK(vime_select(s, c.revision, i, &commit) == VIME_OK);
                CHECK(std::string_view(commit) == "天安");
                CHECK(std::string_view(vime_preedit(s)) == "はんてん");
                CHECK(vime::session_raw_keys(s) == "hantenn");
                picked = true;
                break;
            }
        }
        CHECK(picked);
    }

    // 5. Inflection & particles.
    for (auto [raw, expected] : std::vector<std::pair<std::string_view, std::string_view>>{
             {"tabetakatta", "食べたかった"},
             {"ikimasen", "行きません"},
             {"taberaremasen", "食べられません"},
             {"omoshirokatta", "面白かった"},
             {"benkyoushiteiru", "勉強している"}}) {
        vime_reset(s);
        type(s, raw);
        CHECK(has_candidate(s, expected, 4));
    }

    // 6. Partial selection & reconversion.
    vime_reset(s);
    type(s, "gakkoudesu");
    CHECK(vime_set_range(s, 6) == VIME_OK);
    auto scoped = get(s, 0);
    CHECK(scoped.consumed == 6 && std::string_view(scoped.text) == "学校");
    const char *committed = nullptr;
    CHECK(vime_select(s, scoped.revision, 0, &committed) == VIME_OK);
    CHECK(std::string_view(committed) == "学校");
    CHECK(std::string_view(vime_preedit(s)) == "です");

    vime_reset(s);
    CHECK(vime_reconvert(s, "風邪を引いた") == VIME_OK);
    CHECK(std::string_view(vime_preedit(s)) == "かぜをひいた");
    CHECK(has_candidate(s, "風邪を引いた", 8));

    // 7. Long Japanese sentence with VIME_MIXED_ENGLISH enabled must not degrade to raw lowercase ASCII.
    vime_reset(s);
    type(s, "watashihagakkouniikimasukyouhatenkigayokattadesu");
    {
        auto top = std::string_view(get(s, 0).text);
        CHECK(!top.empty());
        CHECK(top.find("ikimasu") == top.npos && top.find("tenki") == top.npos);
        CHECK(top.find("学校") != top.npos && top.find("天気") != top.npos);
    }
    vime_reset(s);
    type(s, "Swiftnihongo");
    CHECK(std::string_view(get(s, 0).text) == "Swift日本語");
    vime_reset(s);
    type(s, "GitHubde");
    CHECK(std::string_view(get(s, 0).text) == "GitHubで");

    vime_session_destroy(s);
    vime_dictionary_close(d);
}

void test_stage4_demo(const char *dict_path) {
    vime_dictionary *d = nullptr;
    CHECK(vime_dictionary_map(dict_path, &d) == VIME_OK);
    vime_session *s = nullptr;
    CHECK(vime_session_create(d, VIME_ROMAJI, &s) == VIME_OK);

    // DIFF-025: lowercase ASCII when VIME_MIXED_ENGLISH is off, nn' -> ん, q*/fw*/sw*/zw*/yi/xw*.
    CHECK(vime_set_options(s, 0) == VIME_OK);
    type(s, "Kana");
    CHECK(std::string_view(vime_preedit(s)) == "かな");
    vime_reset(s);
    type(s, "kan'i");
    CHECK(std::string_view(vime_preedit(s)) == "かんい");
    vime_reset(s);
    type(s, "kann'i");
    CHECK(std::string_view(vime_preedit(s)) == "かん'い");
    vime_reset(s);
    type(s, "kanna");
    CHECK(std::string_view(vime_preedit(s)) == "かんあ");
    CHECK(vime_backspace(s) == VIME_OK);
    CHECK(std::string_view(vime_preedit(s)) == "かん");
    CHECK(vime_backspace(s) == VIME_OK);
    CHECK(std::string_view(vime_preedit(s)) == "か");
    for (auto [rom, expected] : std::vector<std::pair<std::string_view, std::string_view>>{
             {"gennyu", "げんゆ"}, {"rennai", "れんあい"}, {"konna", "こんあ"},
             {"kannya", "かんや"}, {"tennannhantenn", "てんあんはんてん"}, {"renai", "れない"}}) {
        vime_reset(s);
        type(s, rom);
        CHECK(std::string_view(vime_preedit(s)) == expected);
    }
    for (auto [rom, expected] : std::vector<std::pair<std::string_view, std::string_view>>{
             {"qa", "くぁ"}, {"qi", "くぃ"}, {"qe", "くぇ"}, {"qo", "くぉ"},
             {"qwa", "くぁ"}, {"fwa", "ふぁ"}, {"swa", "すぁ"}, {"zwa", "ずぁ"},
             {"yi", "い"}, {"xwa", "ゎ"}, {"pa-sento", "%"}}) {
        vime_reset(s);
        type(s, rom);
        if (rom == "pa-sento") CHECK(has_candidate(s, expected, 16));
        else CHECK(std::string_view(vime_preedit(s)) == expected);
    }

    // DIFF-026: KeyHitCorrection romajiPrior via vime::plausible_key.
    vime_reset(s);
    CHECK(vime::plausible_key(s, "", U'k'));
    CHECK(vime::plausible_key(s, "k", U'a'));
    CHECK(vime::plausible_key(s, "ky", U'o'));
    CHECK(!vime::plausible_key(s, "ky", U'p'));
    CHECK(!vime::plausible_key(s, "sh", U'p'));
    CHECK(vime::plausible_key(s, "t", U't'));
    CHECK(vime::plausible_key(s, "n", U'k'));
    type(s, "ky");
    CHECK(vime::plausible_key(s, "", U'o'));
    CHECK(!vime::plausible_key(s, "", U'p'));

    // DIFF-027: short kana completion & unspellable literal fallback without VIME_MIXED_ENGLISH.
    vime_reset(s);
    type(s, "kon");
    CHECK(has_candidate(s, "こんにちは", 16));
    vime_reset(s);
    type(s, "gak");
    CHECK(has_candidate(s, "学校", 16));
    vime_reset(s);
    type(s, "nih");
    CHECK(has_candidate(s, "日本", 16));
    vime_reset(s);
    type(s, "xyz");
    CHECK(has_candidate(s, "xyz", 4));

    // DIFF-030: relative date rollover, Reiwa era, weekdays, and all 9 readings.
    vime_reset(s);
    CHECK(vime_set_date(s, 20260331) == VIME_OK);
    for (auto [rom, expected] : std::vector<std::pair<std::string_view, std::string_view>>{
             {"kyou", "2026年3月31日"},
             {"honjitsu", "令和8年3月31日"},
             {"ashita", "2026年4月1日"},
             {"asu", "4月1日(水)"},
             {"asatte", "2026年4月2日"},
             {"ototoi", "2026年3月29日"},
             {"sakujitsu", "2026/03/30"}}) {
        vime_reset(s);
        type(s, rom);
        CHECK(has_candidate(s, expected, 12));
    }

    // Stage E multi-word jpinyin compound + Tier-A word-by-word prefix selection on unfinished tail.
    vime_reset(s);
    CHECK(vime_set_options(s, VIME_PINYIN_KANJI | VIME_MIXED_ENGLISH) == VIME_OK);
    for (char ch : "tushuguanriben"sv) CHECK(vime_type(s, &ch, 1) == VIME_OK);
    CHECK(has_candidate(s, "図書館日本", 8));
    vime_reset(s);
    for (char ch : "tushuguanri"sv) CHECK(vime_type(s, &ch, 1) == VIME_OK);
    {
        auto top = get(s, 0);
        CHECK(std::string_view(top.text) == "図書館" && top.consumed == 9);
        const char *commit = nullptr;
        CHECK(vime_select(s, top.revision, 0, &commit) == VIME_OK);
        CHECK(std::string_view(commit) == "図書館");
        CHECK(std::string_view(vime_preedit(s)) == "り");
        for (char ch : "ben"sv) CHECK(vime_type(s, &ch, 1) == VIME_OK);
        auto next = get(s, 0);
        CHECK(std::string_view(next.text) == "日本" && next.consumed == 5);
    }
    vime_reset(s);
    type(s, "tushuguanxyz");
    CHECK(has_candidate(s, "図書館", 8));
    bool found_prefix = false;
    for (uint32_t i = 0; i < vime_candidate_count(s); ++i) {
        auto c = get(s, i);
        if (std::string_view(c.text) == "図書館") {
            CHECK(c.consumed == 9);
            const char *commit = nullptr;
            CHECK(vime_select(s, c.revision, c.index, &commit) == VIME_OK);
            CHECK(std::string_view(commit) == "図書館");
            CHECK(std::string_view(vime_preedit(s)) == "xyz");
            found_prefix = true;
            break;
        }
    }
    CHECK(found_prefix);

    vime_reset(s);
    {
        // Demo typo/phonetic correction, live_preedit safety, and corrected learning key.
        auto has_spelling = [&](vime_session *sess, std::string_view text) {
            const uint32_t n = std::min(vime_candidate_count(sess), 16u);
            for (uint32_t i = 0; i < n; ++i) {
                auto c = get(sess, i);
                if (std::string_view(c.text) == text &&
                    (vime_candidate_flags(sess, c.revision, i) & VIME_SPELLING))
                    return true;
            }
            return false;
        };
        vime_store *store = nullptr;
        CHECK(vime_store_open(nullptr, &store) == VIME_OK);
        CHECK(vime_session_set_store(s, store) == VIME_OK);

        type(s, "gakkpu");
        CHECK(std::string_view(vime_preedit(s)) == "がっkぷ");
        CHECK(std::string_view(vime_live_preedit(s)) == "がっkぷ");
        CHECK(has_spelling(s, "学校"));
        const uint32_t n = vime_candidate_count(s);
        bool picked = false;
        for (uint32_t i = 0; i < n; ++i) {
            auto c = get(s, i);
            if (std::string_view(c.text) == "学校") {
                const char *commit = nullptr;
                CHECK(vime_select(s, c.revision, i, &commit) == VIME_OK);
                CHECK(std::string_view(commit) == "学校");
                CHECK(vime_acknowledge(s, c.revision, 1) == VIME_OK);
                picked = true;
                break;
            }
        }
        CHECK(picked);
        vime_reset(s);
        type(s, "gakkou");
        CHECK(std::string_view(get(s, 0).text) == "学校");
        for (uint32_t i = 0; i < std::min(vime_candidate_count(s), 16u); ++i)
            CHECK(!(vime_candidate_flags(s, get(s, i).revision, i) & VIME_SPELLING));
        vime_reset(s);

        type(s, "zasshu");
        CHECK(has_spelling(s, "雑誌"));
        vime_reset(s);

        // J11: Japanese typo recovery after leading digits / uppercase tokens without false positives.
        type(s, "3gakkpu");
        CHECK(has_spelling(s, "3学校"));
        vime_reset(s);
        type(s, "3gakkou");
        for (uint32_t i = 0; i < std::min(vime_candidate_count(s), 16u); ++i)
            CHECK(!(vime_candidate_flags(s, get(s, i).revision, i) & VIME_SPELLING));
        vime_reset(s);
        type(s, "AIgakkpu");
        CHECK(has_spelling(s, "AI学校"));
        vime_reset(s);
        type(s, "AIgakkou");
        for (uint32_t i = 0; i < std::min(vime_candidate_count(s), 16u); ++i)
            CHECK(!(vime_candidate_flags(s, get(s, i).revision, i) & VIME_SPELLING));
        vime_reset(s);

        vime_session *ja_direct = nullptr;
        CHECK(vime_session_create(d, VIME_JA, &ja_direct) == VIME_OK);
        type(ja_direct, "かっごう");
        CHECK(has_spelling(ja_direct, "学校"));
        vime_session_destroy(ja_direct);

        // J2: non-eligible Japanese candidates (literal width variant, incomplete completion,
        // and kana-only typo fallback) must not be learned into Personal store.
        auto select_exact = [&](std::string_view surface, uint64_t ack_event) {
            const uint32_t total = vime_candidate_count(s);
            for (uint32_t i = 0; i < total; ++i) {
                auto c = get(s, i);
                if (std::string_view(c.text) == surface) {
                    const char *commit = nullptr;
                    CHECK(vime_select(s, c.revision, i, &commit) == VIME_OK);
                    CHECK(vime_acknowledge(s, c.revision, ack_event) == VIME_UNSUPPORTED);
                    return true;
                }
            }
            return false;
        };
        vime_reset(s);
        type(s, "gakkou");
        CHECK(select_exact("ｶﾞｯｺｳ", 2));
        vime_reset(s);
        type(s, "gakkou");
        CHECK(std::string_view(get(s, 0).text) == "学校");

        vime_reset(s);
        type(s, "gakk");
        CHECK(select_exact("学校", 3));
        vime_reset(s);
        type(s, "gakk");
        for (uint32_t i = 0; i < vime_candidate_count(s); ++i) {
            auto c = get(s, i);
            if (std::string_view(c.text) == "学校")
                CHECK((vime_candidate_flags(s, c.revision, i) & VIME_LEARNED) == 0);
        }

        vime_reset(s);
        type(s, "gakkpu");
        CHECK(select_exact("がっこう", 4));
        vime_reset(s);
        type(s, "gakkou");
        CHECK(std::string_view(get(s, 0).text) == "学校");

        vime_session_set_store(s, nullptr);
        vime_store_close(store);
    }

    vime_session_destroy(s);
    vime_dictionary_close(d);
}

void test_stage4_full(const char *dict_path, const char *cache_dir) {
    vime_dictionary *d = nullptr;
    CHECK(vime_dictionary_map_cached(dict_path, cache_dir, &d) == VIME_OK);
    vime_session *s = nullptr;
    CHECK(vime_session_create(d, VIME_ROMAJI, &s) == VIME_OK);

    // DIFF-027: mixed English works without VIME_PINYIN_KANJI.
    CHECK(vime_set_options(s, VIME_MIXED_ENGLISH) == VIME_OK);
    type(s, "GitHubde");
    CHECK(std::string_view(get(s, 0).text) == "GitHubで");

    // DIFF-031 / DIFF-048: attested jpinyin compound or segmented prefix lookup on full dictionary.
    vime_reset(s);
    CHECK(vime_set_options(s, VIME_PINYIN_KANJI | VIME_MIXED_ENGLISH) == VIME_OK);
    type(s, "jingjiwenti");
    CHECK(has_candidate(s, "経済", 8) || has_candidate(s, "経済問題", 8));
    vime_reset(s);
    type(s, "zhongguojingji");
    CHECK(has_candidate(s, "中国経済", 8) || has_candidate(s, "中国", 8));
    vime_reset(s);
    type(s, "jingjiwentixyz");
    CHECK(has_candidate(s, "経済問題", 8) || has_candidate(s, "経済", 8));

    // DIFF-032: KeyboardReconversionTests (preserved ー in 生ビール, length cap <= 30).
    vime_reset(s);
    CHECK(vime_reconvert(s, "今日は天気がいい") == VIME_OK);
    CHECK(std::string_view(vime_preedit(s)) == "きょうはてんきがいい");
    vime_reset(s);
    CHECK(vime_reconvert(s, "生ビール") == VIME_OK);
    CHECK(std::string_view(vime_preedit(s)) == "なまびーる");
    vime_reset(s);
    std::string too_long;
    for (int i = 0; i < 31; ++i) too_long += "あ";
    CHECK(vime_reconvert(s, too_long.c_str()) == VIME_INVALID_INPUT);

    // Stage 6: Japanese romaji & mixed-sound typo correction suites.
    {
        auto find_corr = [&](vime_session *sess, std::string_view text, std::string_view reading) -> int {
            const uint32_t n = std::min(vime_candidate_count(sess), 24u);
            for (uint32_t i = 0; i < n; ++i) {
                auto c = get(sess, i);
                if (!(vime_candidate_flags(sess, c.revision, i) & VIME_SPELLING)) continue;
                if (!text.empty() && std::string_view(c.text) != text) continue;
                if (!reading.empty() && std::string_view(c.reading) != reading) continue;
                return int(i);
            }
            return -1;
        };
        auto first_corr_index = [&](vime_session *sess) -> int {
            const uint32_t n = std::min(vime_candidate_count(sess), 24u);
            for (uint32_t i = 0; i < n; ++i) {
                auto c = get(sess, i);
                if (vime_candidate_flags(sess, c.revision, i) & VIME_SPELLING) return int(i);
            }
            return -1;
        };

        vime_reset(s);
        CHECK(vime_set_options(s, VIME_MIXED_ENGLISH) == VIME_OK);

        // Long input and verb ending typo correction coverage.
        for (auto [raw, reading] : std::vector<std::pair<std::string_view, std::string_view>>{
                 {"ralmenn", "らーめん"}, {"kolhilwonomu", "こーひーをのむ"}, {"sulpalnoyasai", "すーぱーのやさい"},
                 {"ikimadu", "いきます"}}) {
            vime_reset(s);
            type(s, raw);
            CHECK(find_corr(s, "", reading) >= 0);
        }
        for (auto [raw, expected] : std::vector<std::pair<std::string_view, std::string_view>>{
                 {"shirabemadu", "調べます"}, {"tabemadu", "食べます"}, {"yomimadu", "読みます"},
                 {"kakimadu", "書きます"}, {"okimadu", "起きます"}, {"tsukaimadu", "使います"},
                 {"oshiemadu", "教えます"}, {"benkyoushimadu", "勉強します"},
                 {"hassoushimadu", "発送します"}, {"nihongowobenkyoushimadu", "日本語を勉強します"},
                 {"watashihanihongowobenkyoushiteimadu", "私は日本語を勉強しています"},
                 {"kyouhashitsukanabashodebenkyoushimasu", "今日は静かな場所で勉強します"}}) {
            vime_reset(s);
            type(s, raw);
            CHECK(find_corr(s, expected, "") >= 0);
            const int best_idx = first_corr_index(s);
            CHECK(best_idx >= 0 && best_idx <= 1);
        }
        for (std::string_view valid : {"hassoushimasu", "watashihanihongowobenkyoushiteimasu",
                                       "ra-men", "ko-hi-wonomu", "shimadusan"}) {
            vime_reset(s);
            type(s, valid);
            CHECK(first_corr_index(s) == -1);
        }

        // Mixed-sound pairs and exact reading protection.
        vime_reset(s);
        type(s, "shitsuka");
        CHECK(find_corr(s, "静か", "しずか") >= 0);
        vime_reset(s);
        type(s, "gazogu");
        CHECK(std::string_view(vime_preedit(s)) == "がぞぐ");
        const int kazoku_idx = find_corr(s, "家族", "かぞく");
        CHECK(kazoku_idx >= 0);
        CHECK(find_corr(s, "かぞく", "かぞく") >= 0);
        {
            const char *commit = nullptr;
            auto kc = get(s, uint32_t(kazoku_idx));
            CHECK(vime_select(s, kc.revision, uint32_t(kazoku_idx), &commit) == VIME_OK);
            CHECK(std::string_view(commit) == "家族");
        }
        vime_reset(s);
        type(s, "danabada");
        CHECK(find_corr(s, "七夕", "たなばた") >= 0);
        vime_reset(s);
        type(s, "gasogu");
        CHECK(find_corr(s, "家族", "") == -1);
        vime_reset(s);
        type(s, "shisuga");
        CHECK(find_corr(s, "静か", "") == -1);
        for (auto [valid, lead] : std::vector<std::pair<std::string_view, std::string_view>>{
                 {"shizuka", "静か"}, {"kazoku", "家族"}, {"nihongo", "日本語"}, {"yo-roppa", "ヨーロッパ"}}) {
            vime_reset(s);
            type(s, valid);
            CHECK(first_corr_index(s) == -1);
            CHECK(std::string_view(get(s, 0).text) == lead);
        }

        // Item 0: nn + vowel/y keeps literal ん in preedit while offering n-alternatives.
        struct NnCase { std::string_view rom, pre, cand; };
        for (const auto &tc : std::vector<NnCase>{
                 {"gennyu", "げんゆ", "原油"},
                 {"konna", "こんあ", "こんな"},
                 {"renai", "れない", "恋愛"}}) {
            vime_reset(s);
            type(s, tc.rom);
            CHECK(std::string_view(vime_preedit(s)) == tc.pre);
            CHECK(has_candidate(s, tc.cand, 16));
        }
        vime_reset(s);
        type(s, "renai");
        CHECK(std::string_view(vime_preedit(s)) == "れない");
        CHECK(has_candidate(s, "れんあい", 16));

        // Direct kana two-sound corpus checks.
        vime_session *ja_direct = nullptr;
        CHECK(vime_session_create(d, VIME_JA, &ja_direct) == VIME_OK);
        type(ja_direct, "がぞぐ");
        CHECK(find_corr(ja_direct, "家族", "かぞく") >= 0);
        vime_reset(ja_direct);
        type(ja_direct, "だなばだ");
        CHECK(find_corr(ja_direct, "七夕", "たなばた") >= 0);
        for (std::string_view normal : {"しずか", "かぞく", "たなばた", "たてもの", "てつづき"}) {
            vime_reset(ja_direct);
            type(ja_direct, normal);
            CHECK(first_corr_index(ja_direct) == -1);
        }
        vime_session_destroy(ja_direct);

        // Learned near-reading precedence vs real typo.
        vime_store *store = nullptr;
        CHECK(vime_store_open(nullptr, &store) == VIME_OK);
        CHECK(vime_session_set_store(s, store) == VIME_OK);
        for (uint64_t ev = 1; ev <= 3; ++ev) {
            vime_reset(s);
            type(s, "yobidashi");
            bool selected = false;
            const uint32_t count = vime_candidate_count(s);
            for (uint32_t i = 0; i < count; ++i) {
                auto c = get(s, i);
                if (std::string_view(c.text) == "呼び出し" && c.consumed == 9) {
                    const char *commit = nullptr;
                    CHECK(vime_select(s, c.revision, i, &commit) == VIME_OK);
                    CHECK(vime_acknowledge(s, c.revision, ev) == VIME_OK);
                    selected = true;
                    break;
                }
            }
            CHECK(selected);
        }
        vime_reset(s);
        type(s, "yobidasu");
        CHECK(std::string_view(get(s, 0).text) == "呼び出す");
        CHECK(find_corr(s, "呼び出し", "よびだし") > 0);
        for (auto [typo, lit] : std::vector<std::pair<std::string_view, std::string_view>>{
                 {"yobudashi", "よぶだし"}, {"yobidaahi", "よびだあひ"}}) {
            vime_reset(s);
            type(s, typo);
            auto top = get(s, 0);
            CHECK(std::string_view(top.text) == "呼び出し");
            CHECK((vime_candidate_flags(s, top.revision, 0) & VIME_SPELLING) != 0);
            CHECK(has_candidate(s, lit, 24));
        }

        // J9: multi-word VIME_LEARNED phrase replay in corrections and punctuation bridging.
        {
            vime_reset(s);
            type(s, "shizukanabasho");
            bool learned_phrase = false;
            const uint32_t total = vime_candidate_count(s);
            for (uint32_t i = 0; i < total; ++i) {
                auto c = get(s, i);
                if (std::string_view(c.text) == "静かな場所" && c.consumed == 14) {
                    const char *commit = nullptr;
                    CHECK(vime_select(s, c.revision, i, &commit) == VIME_OK);
                    CHECK(vime_acknowledge(s, c.revision, 4) == VIME_OK);
                    learned_phrase = true;
                    break;
                }
            }
            CHECK(learned_phrase);
            vime_reset(s);
            type(s, "shitsukanabasho");
            CHECK(find_corr(s, "静かな場所", "しずかなばしょ") >= 0);

            vime_reset(s);
            type(s, "hai，soudezu");
            CHECK(find_corr(s, "はい，そうです", "はい，そうです") >= 0);

            vime_reset(s);
            type(s, "3jiikimadu");
            CHECK(find_corr(s, "", "3じいきます") >= 0);
            vime_reset(s);
            type(s, "3jiikimasu");
            CHECK(first_corr_index(s) < 0);
            vime_reset(s);
            type(s, "feng");
            CHECK(has_candidate(s, "ふぇんg", 4));
            vime_reset(s);
            for (char ch : "shentijiankang"sv) CHECK(vime_type(s, &ch, 1) == VIME_OK);
            CHECK(std::string_view(vime_preedit(s)) == "しぇんちじあんかんg");
            vime_reset(s);
            for (char ch : "beijing"sv) CHECK(vime_type(s, &ch, 1) == VIME_OK);
            CHECK(std::string_view(vime_preedit(s)) == "べいじんg");
            vime_reset(s);
            CHECK(vime_set_options(s, VIME_PINYIN_KANJI | VIME_MIXED_ENGLISH) == VIME_OK);
            type(s, "momism");
            CHECK((vime_candidate_flags(s, get(s, 0).revision, 0) & VIME_PINYIN_KANJI) == 0);
            vime_reset(s);
            type(s, "yinhang");
            CHECK(std::string_view(get(s, 0).text) == "銀行" &&
                  (vime_candidate_flags(s, get(s, 0).revision, 0) & VIME_PINYIN_KANJI) != 0);
        }

        vime_session_set_store(s, nullptr);
        vime_store_close(store);
    }

    vime_session_destroy(s);
    vime_dictionary_close(d);
}
} // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: %s <demo.vdict> [full.vdict [cache_dir]]\n", argv[0]);
        return 2;
    }
    test_romaji_and_kana_transcribe();
    test_kana_pad();
    test_width_and_numbers();
    test_n_alternatives();
    test_demo_session_and_prefix(argv[1]);
    test_stage4_demo(argv[1]);
    if (argc >= 3) {
        test_full_dictionary(argv[2], argc >= 4 ? argv[3] : nullptr);
        test_stage4_full(argv[2], argc >= 4 ? argv[3] : nullptr);
    }
    std::printf("japanese tests passed%s\n", argc >= 3 ? " (demo + full dict)" : " (demo)");
    return 0;
}
