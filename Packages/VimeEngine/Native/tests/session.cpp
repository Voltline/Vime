#include "vime/vime.h"
#include <algorithm>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <string>
#include <string_view>
#include <tuple>
#include <vector>

extern "C" int c_api_smoke(vime_dictionary *);

#define CHECK(expr) do { if (!(expr)) { \
    std::cerr << "line " << __LINE__ << ": " #expr "\n"; std::exit(1); \
} } while (false)

using namespace std::string_view_literals;

static void type(vime_session *s, std::string_view text) {
    CHECK(vime_type(s, text.data(), text.size()) == VIME_OK);
}

static vime_candidate get(vime_session *s, uint32_t index = 0) {
    vime_candidate result{};
    CHECK(vime_candidate_at(s, index, &result) == VIME_OK);
    return result;
}

static std::string select(vime_session *s, vime_candidate candidate) {
    const char *text = nullptr;
    CHECK(vime_select(s, candidate.revision, candidate.index, &text) == VIME_OK);
    CHECK(text);
    return text;
}

static void stale(vime_session *s, vime_candidate candidate) {
    const char *text = "unchanged";
    CHECK(vime_select(s, candidate.revision, candidate.index, &text) == VIME_STALE);
    CHECK(!text);
}

static void chinese(vime_session *s) {
    type(s, "nihao");
    CHECK(get(s).text == "你好"sv && get(s).cost == 1 && get(s).consumed == 5);
    CHECK(get(s).reading == "ni hao"sv);
    const auto old = get(s);
    CHECK(vime_set_range(s, 2) == VIME_OK);
    stale(s, old);
    CHECK(get(s).consumed == 2 && vime_candidate_count(s) == 2);
    auto ni = get(s);
    CHECK(select(s, ni) == "你");
    stale(s, ni);
    CHECK(vime_preedit(s) == "hao"sv);
    CHECK(select(s, get(s)) == "好" && vime_preedit(s) == ""sv);
    CHECK(vime_backspace(s) == VIME_OUT_OF_RANGE);
    type(s, "nihao");
    CHECK(select(s, get(s)) == "你好" && vime_candidate_count(s) == 0);

    type(s, "xian");
    CHECK(get(s).text == "先"sv && get(s, 1).text == "西安"sv);
    vime_reset(s);
    type(s, "xi'an");
    CHECK(get(s).text == "西安"sv && get(s).consumed == 5);
    CHECK(vime_candidate_count(s) == 2);
    CHECK(get(s, 1).consumed == 3);
    CHECK(select(s, get(s, 1)) == "西" && vime_preedit(s) == "an"sv);
    CHECK(select(s, get(s)) == "安");
    type(s, "ni'hao");
    CHECK(get(s).cost == 1 && get(s).consumed == 6);
    vime_reset(s);
    type(s, "n'ihao");
    CHECK(vime_candidate_count(s) == 0);
    vime_reset(s);
    type(s, "ni");
    auto saved = get(s);
    type(s, "h");
    stale(s, saved);
    CHECK(vime_preedit(s) == "nih"sv);
    CHECK(vime_backspace(s) == VIME_OK);
    stale(s, saved);
    saved = get(s);
    vime_reset(s);
    type(s, "ni");
    stale(s, saved);
    CHECK(vime_preedit(s) == "ni"sv);
}

static void japanese(vime_session *s) {
    type(s, "かなへんかん");
    CHECK(get(s).text == "仮名変換"sv && get(s).consumed == 6);
    CHECK(vime_set_range(s, 7) == VIME_OUT_OF_RANGE);
    CHECK(vime_set_range(s, 1) == VIME_OK && vime_candidate_count(s) == 0);
    CHECK(vime_set_range(s, 2) == VIME_OK && get(s).text == "仮名"sv);
    CHECK(vime_set_range(s, 0) == VIME_OK && get(s).text == "仮名変換"sv);
    CHECK(vime_set_range(s, 2) == VIME_OK && select(s, get(s)) == "仮名");
    CHECK(vime_preedit(s) == "へんかん"sv);
    CHECK(select(s, get(s)) == "変換");
    type(s, "きょうは");
    CHECK(get(s).text == "今日は"sv);
    CHECK(vime_backspace(s) == VIME_OK && vime_preedit(s) == "きょう"sv);
    CHECK(select(s, get(s, 1)) == "京");
    type(s, "にほんご");
    CHECK(select(s, get(s)) == "日本語");
}

static void romaji(vime_dictionary *d) {
    vime_session *s, *fresh;
    CHECK(vime_session_create(d, VIME_ROMAJI, &s) == VIME_OK);
    CHECK(vime_session_create(d, VIME_ROMAJI, &fresh) == VIME_OK);
    for (auto [keys, kana, text] : std::vector<std::tuple<std::string, std::string, std::string>>{
             {"kanji", "かんじ", "漢字"}, {"konnichiha", "こんいちは", "こんにちは"},
             {"konnnichiha", "こんにちは", "こんにちは"},
             {"gakkou", "がっこう", "学校"}, {"niho'n", "にほ'n", ""}, {"niho!n", "", ""},
             {"hai，", "はい，", ""}, {"sou、", "そう、", ""},
             {"n'hon", "んほn", ""}, {"kanahenkann", "かなへんかん", "仮名変換"},
             {"kanahenkan", "かなへんかn", "仮名変換"}, {"kyou", "きょう", "今日"},
             {"カナ", "かな", "仮名"}, {"matcha", "まっちゃ", ""},
             {"zasshigakkou", "ざっしがっこう", "雑誌学校"}}) {
        if (kana.empty()) {
            CHECK(vime_type(s, keys.data(), keys.size()) == VIME_INVALID_INPUT);
            CHECK(vime_preedit(s) == ""sv);
            continue;
        }
        type(s, keys);
        CHECK(vime_preedit(s) == kana);
        if (!text.empty()) {
            auto selected = get(s);
            CHECK(selected.consumed == (keys == "カナ" ? 2 : keys.size()));
            CHECK(select(s, selected) == text);
            CHECK(vime_restore(s, selected.revision, text.c_str()) == VIME_OK);
            CHECK(vime_preedit(s) == kana);
        }
        vime_reset(s);
    }
    type(s, "kyouha");
    CHECK(vime_set_range(s, 1) == VIME_OUT_OF_RANGE);
    CHECK(vime_set_range(s, 2) == VIME_OUT_OF_RANGE);
    CHECK(vime_set_range(s, 4) == VIME_OK && get(s).consumed == 4);
    CHECK(select(s, get(s)) == "今日" && vime_preedit(s) == "は"sv);
    // A finished kana goes whole, as in the old session.
    CHECK(vime_backspace(s) == VIME_OK && vime_preedit(s) == ""sv);
    CHECK(vime_reconvert(s, "仮名変換") == VIME_OK);
    CHECK(select(s, get(s)) == "仮名変換");

    auto compare_prefix = [&](std::string_view prefix) {
        vime_reset(fresh);
        if (!prefix.empty()) type(fresh, prefix);
        CHECK(vime_preedit(s) == std::string_view(vime_preedit(fresh)));
        CHECK(vime_candidate_count(s) == vime_candidate_count(fresh));
        for (uint32_t i = 0; i < vime_candidate_count(s); ++i) {
            const auto a = get(s, i), b = get(fresh, i);
            CHECK(a.consumed == b.consumed && a.cost == b.cost);
            CHECK(a.text == std::string_view(b.text) && a.reading == std::string_view(b.reading));
        }
    };
    std::string keys;
    for (int i = 0; i < 4; ++i) keys += "kyouhakonnichihagakkoukanahenkan";
    CHECK(keys.size() == 128);
    for (size_t i = 0; i < keys.size(); ++i) {
        type(s, std::string_view(keys).substr(i, 1));
        compare_prefix(std::string_view(keys).substr(0, i + 1));
    }
    CHECK(vime_type(s, "n", 1) == VIME_INVALID_INPUT);
    // Each delete takes the last kana shown. The reference types all the
    // keys afresh and deletes as often.
    for (size_t erased = 1; *vime_preedit(s); ++erased) {
        CHECK(vime_backspace(s) == VIME_OK && erased <= keys.size());
        vime_reset(fresh);
        type(fresh, keys);
        for (size_t i = 0; i < erased; ++i) CHECK(vime_backspace(fresh) == VIME_OK);
        CHECK(vime_preedit(s) == std::string_view(vime_preedit(fresh)));
        CHECK(vime_candidate_count(s) == vime_candidate_count(fresh));
    }
    vime_session_destroy(s);
    vime_session_destroy(fresh);
}

static void japanese_extras(vime_dictionary *d) {
    vime_session *s;
    CHECK(vime_session_create(d, VIME_ROMAJI, &s) == VIME_OK);
    CHECK(vime_set_date(s, 20230229) == VIME_INVALID_ARGUMENT);
    CHECK(vime_set_date(s, 20240229) == VIME_OK);
    CHECK(vime_set_options(s, VIME_PINYIN_KANJI | VIME_MIXED_ENGLISH) == VIME_OK);
    type(s, "tushuguan");
    CHECK(vime_live_preedit(s) == "図書館"sv);
    CHECK(vime_candidate_flags(s, get(s).revision, 0) == VIME_PINYIN_KANJI);
    CHECK(get(s).reading == "としょかん"sv && get(s).consumed == 9);
    CHECK(select(s, get(s)) == "図書館");
    type(s, "kanji");
    CHECK(vime_live_preedit(s) == "漢字"sv && vime_preedit(s) == "かんじ"sv);
    CHECK(select(s, get(s)) == "漢字");
    type(s, "Swiftnihongo");
    CHECK(vime_candidate_flags(s, get(s).revision, 0) == VIME_MIXED_ENGLISH);
    CHECK(select(s, get(s)) == "Swift日本語");
    type(s, "123");
    CHECK(select(s, get(s, 2)) == "一二三");
    for (auto [keys, expected] : {std::pair{"１２3", "壱百弐拾参"}, {"10005", "一万五"},
                                  {"5kiro", "5kg"}, {"９みり", "９mL"}, {"きろ", "km"},
                                  {"ぱ－せんと", "％"}, {"10pa-sento", "10%"}}) {
        type(s, keys);
        uint32_t i = 0;
        while (i < vime_candidate_count(s) && std::string_view(get(s, i).text) != expected) ++i;
        CHECK(i < vime_candidate_count(s));
        CHECK(select(s, get(s, i)) == expected && vime_preedit(s) == ""sv);
    }
    type(s, "ashita");
    bool matched = false;
    for (uint32_t i = 0; i < vime_candidate_count(s); ++i) {
        const auto item = get(s, i);
        if (vime_candidate_flags(s, item.revision, i) != VIME_CALENDAR) continue;
        CHECK(select(s, item) == "2024年3月1日");
        matched = true;
        break;
    }
    CHECK(matched);
    vime_session_destroy(s);

    std::vector<std::string> results;
    auto collect = [](void *ctx, const char *text, const char *, uint32_t) {
        static_cast<std::vector<std::string> *>(ctx)->emplace_back(text);
    };
    for (auto term : {"neko", "ネコ", "ねこ", "Cat"}) {
        results.clear();
        CHECK(vime_emoji_search(d, term, 1, collect, &results) == VIME_OK);
        CHECK(results.size() == 1 && results[0] == "🐈");
    }
    results.clear();
    CHECK(vime_emoji_search(d, "cat", 2, collect, &results) == VIME_OK);
    CHECK(results.size() == 2 && results[1] == "🐱");
    results.clear();
    CHECK(vime_japanese_next(d, "日本", 2, collect, &results) == VIME_OK);
    CHECK(results.size() == 2 && results[0] == "を" && results[1] == "は");
}

static void korean(vime_dictionary *d) {
    vime_session *s;
    CHECK(vime_session_create(d, VIME_KOREAN, &s) == VIME_OK);
    auto has = [&](std::string_view text, uint32_t flag) {
        for (uint32_t i = 0; i < vime_candidate_count(s); ++i) {
            const auto item = get(s, i);
            if (text == item.text && (vime_candidate_flags(s, item.revision, i) & flag)) return true;
        }
        return false;
    };
    type(s, "ㅎㅏㄴ");
    CHECK(has("한글", VIME_COMPLETION));
    type(s, "ㄱㅡㄹ");
    CHECK(has("한글은", VIME_PARTICLE));
    const auto old = get(s);
    CHECK(old.consumed == 6 && select(s, old) == "한글");
    CHECK(vime_restore(s, old.revision, "한글") == VIME_OK);
    for (auto text : {"한그"sv, "한ㄱ"sv, "한"sv, ""sv}) {
        CHECK(vime_backspace(s) == VIME_OK);
        CHECK(vime_preedit(s) == text);
    }
    CHECK(vime_backspace(s) == VIME_OUT_OF_RANGE);
    type(s, "ㄷㅏㄹㄱ");
    CHECK(vime_preedit(s) == "닭"sv);
    type(s, "ㅏ");
    CHECK(vime_preedit(s) == "달가"sv);
    CHECK(vime_backspace(s) == VIME_OK && vime_preedit(s) == "달ㄱ"sv);
    CHECK(vime_backspace(s) == VIME_OK && vime_preedit(s) == "달"sv);
    vime_reset(s);
    type(s, "ㄱㅗㅏ");
    CHECK(vime_preedit(s) == "과"sv);
    CHECK(vime_backspace(s) == VIME_OK && vime_preedit(s) == "고"sv);
    vime_reset(s);
    type(s, "한글");
    CHECK(select(s, get(s)) == "한글");
    type(s, "ㅗㄷㅣ");
    CHECK(has("hello", VIME_COMPLETION));
    type(s, "ㅣㅐ");
    CHECK(has("hello", VIME_MIXED_ENGLISH));
    CHECK(get(s, 0).text == "hello"sv);
    vime_reset(s);
    type(s, "ㅎㅐㅐㅇ");
    CHECK(get(s, 0).text == "good"sv);
    vime_reset(s);
    type(s, "ㅎㅏㄴㄷㅡㄹ");
    CHECK(has("한글", VIME_SPELLING));
    auto no_spelling = [&] {
        for (uint32_t i = 0; i < vime_candidate_count(s); ++i) {
            const auto item = get(s, i);
            if (vime_candidate_flags(s, item.revision, i) & VIME_SPELLING) return false;
        }
        return true;
    };
    for (auto typo : {"ㅎㄴㅏㄱㅡㄹ"sv, "ㅎㄴㄱㅡㄹ"sv, "ㅎㅏㅏㄴㄱㅡㄹ"sv, "ㅎㅑㄴㄱㅡㄹ"sv}) {
        vime_reset(s);
        type(s, typo);
        CHECK(has("한글", VIME_SPELLING));
    }
    for (auto valid : {"ㅎㅏㄴㄱㅡㄹ"sv, "ㅎㅏㄴㄱㅡㄹㅇㅡㄴ"sv}) {
        vime_reset(s);
        type(s, valid);
        CHECK(no_spelling());
    }
    vime_reset(s);
    type(s, "ㅎㅏㄴㄱㅡㄹ");
    for (auto particle : {"한글은"sv, "한글이"sv, "한글을"sv, "한글에"sv, "한글에서"sv, "한글로"sv})
        CHECK(has(particle, VIME_PARTICLE));
    type(s, "ㅇㅔㅅ");
    CHECK(has("한글에서", VIME_PARTICLE));
    vime_reset(s);
    type(s, "ㅎㅏㄴㄱㅡㄹㅎㅏㄴㅌ");
    CHECK(has("한글한테", VIME_PARTICLE));
    vime_reset(s);
    {
        vime_store *st = nullptr;
        CHECK(vime_store_open(nullptr, &st) == VIME_OK);
        CHECK(vime_session_set_store(s, st) == VIME_OK);
        type(s, "ㅎㅏㄴㄱㅡㄹㅂㅏㅇㅣㅁㅣ");
        const auto oov_full = get(s, 0);
        CHECK(oov_full.text == "한글바이미"sv && select(s, oov_full) == "한글바이미");
        CHECK(vime_acknowledge(s, oov_full.revision, 1) == VIME_OK);
        type(s, "ㅎㅏㄴ");
        CHECK(get(s, 0).text != "한글바이미"sv);
        CHECK(has("한글바이미", VIME_LEARNED));
        vime_candidate second{};
        for (uint32_t i = 0; i < vime_candidate_count(s); ++i) {
            if (get(s, i).text == "한글바이미"sv) { second = get(s, i); break; }
        }
        CHECK(second.text == "한글바이미"sv);
        CHECK(select(s, second) == "한글바이미");
        CHECK(vime_acknowledge(s, second.revision, 2) == VIME_OK);
        type(s, "ㅎㅏㄴ");
        CHECK(get(s, 0).text == "한글바이미"sv &&
              (vime_candidate_flags(s, get(s, 0).revision, 0) & VIME_LEARNED));
        CHECK(vime_session_set_store(s, nullptr) == VIME_OK);
        vime_store_close(st);
    }
    vime_session_destroy(s);

    CHECK(vime_session_create(d, VIME_CHEONJIIN, &s) == VIME_OK);
    for (const auto &[keys, expected] : std::vector<std::pair<std::string_view, std::string_view>>{
             {"ㄱㆍ", "ㄱㆍ"}, {"ㄱㆍㆍ", "ㄱᆢ"}, {"ㄱㆍㆍㆍㅣ", "거"},
             {"ㄱㆍㆍㅣ", "겨"}, {"ㄱㄱㄱㄱㅣㆍ", "가"}, {"ㅅㅅㅣㆍㄴㄱㅡㄴㄴ", "한글"},
             {"ㅅㅣㆍㄴㄴㅣㆍㅇ", "사랑"}, {"ㅅㅅㅣㆍㅣㅅㅅㅅㅇㆍㅣ", "했어"},
             {"ㆍㅡㅣㆍㅣ", "ㅙ"}, {"ㅡㆍㆍㅣㅣ", "ㅞ"}, {"ㄱㅣㆍㄱㆍㅣ", "가거"}}) {
        type(s, keys);
        CHECK(get(s).text == expected && get(s).consumed == keys.size() / 3);
        CHECK(select(s, get(s)) == expected);
    }
    CHECK(vime_tap(s, "ㄱ", 0) == VIME_OK);
    CHECK(vime_tap(s, "ㄱ", 999) == VIME_OK && vime_preedit(s) == "ㅋ"sv);
    CHECK(vime_tap(s, "ㄱ", 1000) == VIME_OK && vime_preedit(s) == "ㅋㄱ"sv);
    CHECK(vime_tap(s, "ㄱㄱ", 0) == VIME_INVALID_INPUT);
    CHECK(vime_backspace(s) == VIME_OK && vime_preedit(s) == "ㅋ"sv);
    CHECK(vime_backspace(s) == VIME_OK && vime_preedit(s) == ""sv);
    type(s, "ㄱㅣㆍㆍ");
    CHECK(vime_preedit(s) == "갸"sv);
    CHECK(vime_backspace(s) == VIME_OK && vime_preedit(s) == "가"sv);
    CHECK(vime_backspace(s) == VIME_OK && vime_preedit(s) == "기"sv);
    vime_session_destroy(s);
}

static void invalid(vime_session *s) {
    vime_reset(s);
    type(s, "ni");
    const auto saved = get(s);
    for (auto text : {""sv, "h!"sv, "a\0b"sv, "''"sv, "あ"sv, "\x80"sv, "\xc1\x81"sv,
                      "\xe0\x80\x80"sv, "\xed\xa0\x80"sv, "\xf4\x90\x80\x80"sv, "\xe3\x81"sv}) {
        CHECK(vime_type(s, text.data(), text.size()) == VIME_INVALID_INPUT);
        CHECK(vime_preedit(s) == "ni"sv && get(s).revision == saved.revision);
    }
    vime_candidate out{};
    CHECK(vime_candidate_at(s, UINT32_MAX, &out) == VIME_OUT_OF_RANGE);
    const char *commit;
    CHECK(vime_select(s, saved.revision, UINT32_MAX, &commit) == VIME_OUT_OF_RANGE && !commit);
    CHECK(select(s, saved) == "你");
    type(s, std::string(128, 'i'));
    CHECK(vime_type(s, "i", 1) == VIME_INVALID_INPUT);
    for (int i = 0; i < 128; ++i) CHECK(vime_backspace(s) == VIME_OK);
}

// Independent, exhaustive segmentation for a subset of demo.tsv. No trie or beam.
struct Result {
    uint32_t cost;
    std::string text;
    std::string reading;
    uint8_t words = 0;
    auto operator<=>(const Result &) const = default;
};

static void enumerate(std::string_view keys, const Result &path, std::vector<Result> &out) {
    struct Word { std::string_view keys; const char *reading; const char *text; uint32_t cost; };
    static const Word words[] = {
        {"ni","ni","你",2}, {"ni","ni","尼",8}, {"hao","hao","好",3},
        {"hao","hao","号",9}, {"nihao","ni hao","你好",1}
    };
    if (keys.empty()) { out.push_back(path); return; }
    for (const auto &word : words) {
        if (!keys.starts_with(word.keys)) continue;
        enumerate(keys.substr(word.keys.size()), {path.cost + word.cost, path.text + word.text,
                  path.reading + (path.reading.empty() ? "" : " ") + word.reading,
                  uint8_t(path.words + 1)}, out);
    }
}

static void compare(vime_session *s, const std::string &keys) {
    CHECK(vime_preedit(s) == keys);
    uint32_t index = 0;
    bool have_group = false;
    for (size_t length = keys.size(); length; --length) {
        std::vector<Result> all;
        enumerate(std::string_view(keys).substr(0, length), {}, all);
        std::sort(all.begin(), all.end());
        std::vector<std::string> seen;
        const bool primary = !have_group;
        for (const auto &expected : all) {
            if (std::find(seen.begin(), seen.end(), expected.text) != seen.end()) continue;
            seen.push_back(expected.text);
            if (primary || expected.words == 1) {
                const auto candidate = get(s, index++);
                CHECK(candidate.consumed == length && candidate.cost == expected.cost);
                CHECK(candidate.text == expected.text && candidate.reading == expected.reading);
            }
            if (seen.size() == 8) break;
        }
        if (!seen.empty()) have_group = true;
    }
    CHECK(index == vime_candidate_count(s));
}

static void chinese_long_sentence_prefixes(vime_dictionary *d) {
    vime_session *s = nullptr;
    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    // 6-char, 3-word sentence: 你好 + 世界 + 上海 (19 keys).
    // Expect full-span paths, then 1 natural word-boundary half-sentence (你好世界),
    // then only genuine single-word prefixes (你好, 你, 尼) — no intermediate multi-word splices (你好世).
    type(s, "nihaoshijieshanghai");
    std::vector<std::pair<std::string, uint32_t>> list;
    for (uint32_t i = 0, n = vime_candidate_count(s); i < n; ++i) {
        auto c = get(s, i);
        list.emplace_back(c.text, c.consumed);
    }
    CHECK(!list.empty() && list.front().first == "你好世界上海"sv && list.front().second == 19);
    auto find_entry = [&](std::string_view text) -> int {
        for (size_t i = 0; i < list.size(); ++i)
            if (list[i].first == text) return int(i);
        return -1;
    };
    const int half = find_entry("你好世界");
    const int word = find_entry("你好");
    const int single = find_entry("你");
    CHECK(half > 0 && list[size_t(half)].second == 11);
    CHECK(word > half && list[size_t(word)].second == 5);
    CHECK(single > word && list[size_t(single)].second == 2);
    CHECK(find_entry("你好世") == -1);
    // Selecting the natural half-sentence leaves only the remaining pinyin.
    const char *commit = nullptr;
    auto half_cand = get(s, uint32_t(half));
    CHECK(vime_select(s, half_cand.revision, half_cand.index, &commit) == VIME_OK);
    CHECK(commit && commit == "你好世界"sv);
    CHECK(vime_preedit(s) == "shanghai"sv && get(s).text == "上海"sv);
    // Shorter (<6 chars) 2-word sentence emits no half-sentence, only full-span + single words.
    vime_reset(s);
    type(s, "nihaoshijie");
    list.clear();
    for (uint32_t i = 0, n = vime_candidate_count(s); i < n; ++i) {
        auto c = get(s, i);
        list.emplace_back(c.text, c.consumed);
    }
    CHECK(!list.empty() && list.front().first == "你好世界"sv && list.front().second == 11);
    CHECK(find_entry("你好世") == -1);
    CHECK(find_entry("你好") > 0 && find_entry("你") > find_entry("你好"));
    vime_session_destroy(s);
}

static void replay(vime_session *s) {
    for (int mask = 0; mask < 32; ++mask) {
        vime_reset(s);
        std::string input, keys;
        for (int i = 0; i < 5; ++i) input += (mask >> i) & 1 ? "ni" : "hao";
        for (char c : input) {
            type(s, {&c, 1});
            keys += c;
            compare(s, keys);
        }
        while (!keys.empty()) {
            CHECK(vime_backspace(s) == VIME_OK);
            keys.pop_back();
            compare(s, keys);
        }
    }
}

static void chinese_layouts(vime_dictionary *d) {
    vime_session *s;
    CHECK(vime_session_create(d, VIME_NINE_KEY, &s) == VIME_OK);
    type(s, "64426");
    auto first = get(s);
    CHECK(first.text == "你好"sv);
    CHECK(vime_lock_syllable(s, "ma") == VIME_INVALID_INPUT);
    CHECK(get(s).revision == first.revision);
    CHECK(vime_lock_syllable(s, "mi") == VIME_OK);
    stale(s, first);
    CHECK(get(s).text == "米号"sv && vime_locked_syllable(s) == "mi"sv);
    type(s, "4");
    CHECK(vime_backspace(s) == VIME_OK && get(s).text == "米号"sv);
    CHECK(vime_backspace(s) == VIME_OK && !vime_locked_syllable(s));
    CHECK(vime_preedit(s) == "64426"sv && get(s).text == "你好"sv);
    CHECK(vime_lock_syllable(s, "ni") == VIME_OK);
    CHECK(vime_lock_next(s, "gan") == VIME_OK);
    CHECK(vime_locked_syllable(s) == "ni gan"sv && get(s).text == "你敢"sv);
    CHECK(vime_backspace(s) == VIME_OK && vime_locked_syllable(s) == "ni"sv);
    CHECK(vime_lock_next(s, "hao") == VIME_OK && get(s).text == "你好"sv);
    CHECK(vime_lock_next(s, "hao") == VIME_INVALID_INPUT);
    CHECK(vime_backspace(s) == VIME_OK && vime_locked_syllable(s) == "ni"sv);
    CHECK(vime_set_range(s, 2) == VIME_OK && select(s, get(s)) == "你");
    CHECK(!vime_locked_syllable(s) && vime_preedit(s) == "426"sv);
    CHECK(select(s, get(s)) == "好");
    type(s, "64'426");
    CHECK(vime_lock_next(s, "ni") == VIME_OK && vime_lock_next(s, "gan") == VIME_OK);
    CHECK(vime_set_range(s, 2) == VIME_OK && select(s, get(s)) == "你");
    CHECK(vime_locked_syllable(s) == "gan"sv && get(s).text == "敢"sv);
    CHECK(vime_backspace(s) == VIME_OK && !vime_locked_syllable(s));
    CHECK(get(s).text == "好"sv);
    vime_session_destroy(s);

    struct Case { uint32_t language; const char *keys; const char *text; };
    const Case layouts[] = {
        {VIME_SHUANGPIN, "nihc", "你好"}, {VIME_BOPOMOFO, "ㄋㄧˇㄏㄠˇ", "你好"},
        {VIME_CANGJIE, "onf", "你"}, {VIME_QUICK, "of", "你"}, {VIME_WUBI, "wqi", "你"},
        {VIME_JYUTPING, "neihou", "你好"}
    };
    for (const auto &example : layouts) {
        CHECK(vime_session_create(d, example.language, &s) == VIME_OK);
        type(s, example.keys);
        const auto chosen = get(s);
        CHECK(select(s, chosen) == example.text);
        CHECK(vime_preedit(s) == ""sv);
        CHECK(vime_restore(s, chosen.revision, example.text) == VIME_OK);
        CHECK(vime_preedit(s) == std::string_view(example.keys));
        stale(s, chosen);
        CHECK(vime_restore(s, chosen.revision, example.text) == VIME_STALE);
        vime_reset(s);
        CHECK(vime_reconvert(s, example.text) == VIME_OK);
        CHECK(select(s, get(s)) == example.text);
        vime_session_destroy(s);
    }

    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    type(s, "xian");
    CHECK(vime_lock_syllable(s, "xi") == VIME_OK && get(s).text == "西安"sv);
    CHECK(vime_lock_syllable(s, "xian") == VIME_OK && get(s).text == "先"sv);
    vime_session_destroy(s);

    std::vector<std::string> found;
    auto receive = [](void *context, const char *text, const char *reading, uint32_t) {
        static_cast<std::vector<std::string> *>(context)->push_back(std::string(text) + "/" + reading);
    };
    CHECK(vime_lookup(d, VIME_ZH, "你", 0, 2, receive, &found) == VIME_OK);
    CHECK(found.size() == 1 && found.front() == "你/ni");
    found.clear();
    CHECK(vime_lookup(d, VIME_ZH, "你", 1, 2, receive, &found) == VIME_OK);
    CHECK(found.size() == 1 && found.front() == "好/ni hao");

    // DIFF-056: Multi-syllable toned Jyutping preserves word.breaks while matching syllables.
    CHECK(vime_session_create(d, VIME_JYUTPING, &s) == VIME_OK);
    type(s, "nei5hou2");
    CHECK(get(s).text == "你好"sv && get(s).consumed == 8);
    vime_session_destroy(s);

    // DIFF-053: Korean 1-jamo prefix completion.
    CHECK(vime_session_create(d, VIME_KOREAN, &s) == VIME_OK);
    type(s, "ㅎ");
    CHECK(get(s).text == "ㅎ"sv && get(s, 1).text == "한글"sv &&
          (vime_candidate_flags(s, get(s, 1).revision, 1) & VIME_COMPLETION));
    vime_session_destroy(s);

    // DIFF-054: English mixed-case completion and URL/mention/quote glide spacing.
    CHECK(vime_session_create(d, VIME_ENGLISH, &s) == VIME_OK);
    type(s, "swi");
    CHECK(get(s).text == "Swift"sv);
    for (auto before : {"http://", "user@", "「", "—"}) CHECK(!vime_glide_needs_space(before));
    CHECK(vime_glide_needs_space("hello") == 1);
    vime_session_destroy(s);

    // DIFF-050: Shuangpin 1st-key initial display & scheme-aware initial abbreviations.
    CHECK(vime_session_create(d, VIME_SHUANGPIN, &s) == VIME_OK);
    CHECK(vime_set_shuangpin(s, "flypy") == VIME_OK);
    CHECK(vime_set_options(s, VIME_INITIALS | VIME_DISPLAY_READING) == VIME_OK);
    type(s, "u");
    CHECK(vime_preedit(s) == "sh"sv);
    vime_reset(s);
    type(s, "vg");
    CHECK(get(s).text == "中国"sv && vime_preedit(s) == "zh g"sv &&
          (vime_candidate_flags(s, get(s).revision, 0) & VIME_INITIALS));
    vime_session_destroy(s);

    // DIFF-021: Nine-Key prefix completions, abbreviation rail, and reading layout with options enabled.
    CHECK(vime_session_create(d, VIME_NINE_KEY, &s) == VIME_OK);
    CHECK(vime_set_options(s, VIME_INITIALS | VIME_DISPLAY_READING) == VIME_OK);
    type(s, "6");
    CHECK(vime_candidate_count(s) > 0 && vime_preedit(s) == "n"sv);
    vime_reset(s);
    type(s, "6442");
    CHECK(get(s).text == "你好"sv && vime_preedit(s) == "ni ha"sv);
    vime_reset(s);
    type(s, "94");
    CHECK(get(s).text == "中国"sv && vime_preedit(s) == "z g"sv);
    vime_reset(s);
    type(s, "64426");
    std::vector<std::string> nk_syls;
    CHECK(vime_syllables(s, [](void *ctx, const char *, const char *reading, uint32_t) {
        static_cast<std::vector<std::string> *>(ctx)->emplace_back(reading);
    }, &nk_syls) == VIME_OK);
    CHECK(!nk_syls.empty() && std::find(nk_syls.begin(), nk_syls.end(), "ni") != nk_syls.end());
    CHECK(std::find(nk_syls.begin(), nk_syls.end(), "n") != nk_syls.end());
    CHECK(std::find(nk_syls.begin(), nk_syls.end(), "m") != nk_syls.end());
    CHECK(vime_lock_syllable(s, "n") == VIME_OK);
    CHECK(get(s).text == "你好"sv);
    for (uint32_t i = 0; i < std::min<uint32_t>(8, vime_candidate_count(s)); ++i)
        CHECK(get(s, i).text != "米号"sv);
    vime_session_destroy(s);
}

static void chinese_edits(vime_dictionary *d) {
    vime_session *s;
    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    type(s, "nihao");
    CHECK(vime_set_range(s, 2) == VIME_OK);
    const auto prefix = get(s);
    CHECK(select(s, prefix) == "你");
    CHECK(vime_restore(s, prefix.revision, "尼") == VIME_STALE);
    CHECK(vime_preedit(s) == "hao"sv);
    CHECK(vime_restore(s, prefix.revision, "你") == VIME_OK);
    CHECK(vime_preedit(s) == "nihao"sv && get(s).consumed == 2);
    auto again = get(s);
    CHECK(select(s, again) == "你");
    type(s, "n");
    CHECK(vime_restore(s, again.revision, "你") == VIME_STALE);
    vime_reset(s);
    CHECK(vime_reconvert(s, "中國你好") == VIME_OK);
    CHECK(vime_preedit(s) == "zhongguonihao"sv);
    auto simplified = get(s);
    CHECK(vime_set_script(s, VIME_TRADITIONAL) == VIME_OK);
    stale(s, simplified);
    CHECK(select(s, get(s)) == "中國你好");
    type(s, "lifa");
    CHECK(select(s, get(s)) == "理髮");
    type(s, "ruanjian");
    CHECK(vime_set_script(s, VIME_TAIWAN) == VIME_OK);
    CHECK(select(s, get(s)) == "軟體");
    CHECK(vime_reconvert(s, "陌生詞") == VIME_INVALID_INPUT);
    CHECK(vime_set_script(s, VIME_ORIGINAL) == VIME_OK);
    CHECK(vime_set_options(s, VIME_SPELLING | VIME_MIXED_ENGLISH) == VIME_OK);
    for (const auto &text : {"nihaoo"sv, "niaho"sv, "niho"sv, "nihap"sv}) {
        type(s, text);
        auto candidate = get(s);
        CHECK(candidate.consumed == text.size());
        CHECK(vime_candidate_flags(s, candidate.revision, 0) & VIME_SPELLING);
        CHECK(select(s, candidate) == "你好");
        CHECK(vime_restore(s, candidate.revision, "你好") == VIME_OK);
        CHECK(vime_preedit(s) == text);
        vime_reset(s);
    }
    type(s, "nihaoswift");
    CHECK(vime_candidate_flags(s, get(s).revision, 0) & VIME_MIXED_ENGLISH);
    CHECK(select(s, get(s)) == "你好Swift");
    CHECK(vime_set_options(s, VIME_FUZZY | VIME_INITIALS) == VIME_OK);
    type(s, "nh");
    CHECK(vime_candidate_flags(s, get(s).revision, 0) == VIME_INITIALS);
    CHECK(select(s, get(s)) == "你好");
    CHECK(vime_set_options(s, 0) == VIME_OK);
    type(s, "nih");
    CHECK(get(s).consumed == 2);
    vime_reset(s);
    CHECK(vime_set_options(s, VIME_INITIALS) == VIME_OK);
    for (auto keys : {"nih"sv, "nhao"sv, "ni'h"sv, "n'hao"sv}) {
        type(s, keys);
        const auto first = get(s);
        CHECK(first.consumed == keys.size() && first.reading == "ni hao"sv);
        CHECK(vime_candidate_flags(s, first.revision, 0) == VIME_INITIALS);
        for (uint32_t j = 1; j < vime_candidate_count(s); ++j) CHECK(get(s, j).text != "你好"sv);
        CHECK(select(s, first) == "你好");
        CHECK(vime_restore(s, first.revision, "你好") == VIME_OK && vime_preedit(s) == keys);
        vime_reset(s);
    }
    // A lone initial or an unfinished syllable reads as the start of one.
    type(s, "x");
    CHECK(get(s).consumed == 1 && std::string_view(get(s).reading).starts_with("x") &&
          (vime_candidate_flags(s, get(s).revision, 0) & VIME_INITIALS));
    vime_reset(s);
    type(s, "nih");
    CHECK(get(s).text == "你好"sv);
    vime_reset(s);
    type(s, "nihao");
    CHECK(get(s).text == "你好"sv && vime_candidate_flags(s, get(s).revision, 0) == 0);
    for (uint32_t j = 1; j < vime_candidate_count(s); ++j) CHECK(get(s, j).text != "你好"sv);
    CHECK(vime_set_range(s, 3) == VIME_OK && get(s).consumed == 3);
    CHECK(vime_set_range(s, 0) == VIME_OK);
    CHECK(vime_backspace(s) == VIME_OK && vime_backspace(s) == VIME_OK);
    CHECK(get(s).consumed == 3 && get(s).text == "你好"sv);
    type(s, "shijie");
    CHECK(vime_set_caret(s, 3) == VIME_OK && get(s).consumed == 3);
    CHECK(select(s, get(s)).empty() && vime_preedit(s) == "你好shijie"sv && vime_caret(s) == 8);
    CHECK(select(s, get(s)) == "你好世界");
    type(s, "nihaom");
    CHECK(get(s).reading == "ni hao ma"sv && get(s).consumed == 6);
    CHECK(select(s, get(s)) == "你好吗");
    type(s, "nihm");
    CHECK(get(s).text == "你会吗"sv && get(s, 1).text == "你好吗"sv);
    vime_reset(s);
    for (auto keys : {"n'ih"sv, "neih"sv, "nhe"sv}) {
        type(s, keys);
        for (uint32_t j = 0; j < vime_candidate_count(s); ++j)
            CHECK(get(s, j).consumed < keys.size() || get(s, j).text != "你好"sv);
        vime_reset(s);
    }
    CHECK(vime_set_options(s, VIME_FUZZY | VIME_INITIALS) == VIME_OK);
    type(s, "zongguo");
    CHECK(vime_candidate_flags(s, get(s).revision, 0) == VIME_FUZZY);
    CHECK(select(s, get(s)) == "中国");
    type(s, "lihao");
    CHECK(select(s, get(s)) == "你好");
    auto grouped = [&](uint32_t group, const char *keys, const char *word, bool expected) {
        CHECK(vime_set_options(s, group) == VIME_OK);
        type(s, keys);
        bool matched = false;
        for (uint32_t i = 0; i < vime_candidate_count(s); ++i) {
            vime_candidate c{};
            CHECK(vime_candidate_at(s, i, &c) == VIME_OK);
            if (std::string_view(c.text) == word && vime_candidate_flags(s, c.revision, i) == VIME_FUZZY)
                matched = true;
        }
        CHECK(matched == expected);
        vime_reset(s);
    };
    for (auto group : {VIME_FUZZY_RETROFLEX, VIME_FUZZY_NASAL, VIME_FUZZY_INITIALS}) {
        grouped(group, "zongguo", "中国", group == VIME_FUZZY_RETROFLEX);
        grouped(group, "ang", "安", group == VIME_FUZZY_NASAL);
        grouped(group, "lihao", "你好", group == VIME_FUZZY_INITIALS);
    }
    vime_session_destroy(s);
}

static void english(vime_dictionary *d) {
    vime_session *s;
    CHECK(vime_session_create(d, VIME_ENGLISH, &s) == VIME_OK);
    auto edit = [&](std::string_view replace, std::string_view insert) {
        vime_edit item{};
        CHECK(vime_take_edit(s, &item) == VIME_OK);
        CHECK(item.revision && item.replace_before == replace && item.insert == insert);
        CHECK(vime_take_edit(s, &item) == VIME_STALE);
        CHECK(vime_preedit(s) == ""sv);
    };
    for (auto text : {"Hi, "sv, "USER@Example.com"sv, " https://Vime.test/ABC "sv,
                      "中文 Hello, I'm here.\n"sv, "don't "sv}) {
        type(s, text);
        edit("", text);
    }
    type(s, "Hel");
    edit("", "Hel");
    auto word = get(s);
    CHECK(word.text == "Hello"sv && word.consumed == 3);
    CHECK(select(s, word) == "Hello");
    edit("Hel", "Hello");
    stale(s, word);
    CHECK(vime_restore(s, word.revision, "Hello") == VIME_OK);
    edit("Hello", "Hel");
    CHECK(vime_backspace(s) == VIME_OK);
    edit("l", "");
    type(s, " dont");
    edit("", " dont");
    CHECK(select(s, get(s)) == "don't");
    edit("dont", "don't");
    vime_reset(s);
    type(s, "HELO");
    edit("", "HELO");
    CHECK(vime_touch(s, {8, 0}, nullptr) == VIME_OK);
    edit("", "o");
    vime_reset(s);
    type(s, "hlelo");
    edit("", "hlelo");
    CHECK(get(s).text == "hello"sv);
    auto saved = get(s);
    vime_point bad[]{{0, 0}, {0, 0}};
    CHECK(vime_glide(s, bad, 2, nullptr) == VIME_INVALID_INPUT);
    CHECK(get(s).revision == saved.revision);
    vime_point path[]{{5.5f,1}, {2,0}, {8.5f,1}, {8.5f,1}, {8,0}};
    CHECK(vime_glide(s, path, 5, nullptr) == VIME_OK);
    stale(s, saved);
    CHECK(get(s).text == "hello"sv);
    CHECK(vime_candidate_flags(s, get(s).revision, 0) == VIME_GLIDE);
    CHECK(select(s, get(s)) == "hello");
    edit("", "hello");
    CHECK(vime_glide_needs_space("Hi,") && vime_glide_needs_space("say \"hi\""));
    for (auto before : {"", "Hi ", "say \"", "line\n", "('", "“"})
        CHECK(!vime_glide_needs_space(before));
    vime_session_destroy(s);
}

static void carets(vime_dictionary *d) {
    CHECK(vime_caret(nullptr) == 0 && vime_set_caret(nullptr, 0) == VIME_INVALID_ARGUMENT);
    vime_session *s;
    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    auto move = [&](uint32_t requested, uint32_t actual) {
        const std::string before = vime_preedit(s);
        CHECK(vime_set_caret(s, requested) == VIME_OK);
        CHECK(vime_preedit(s) == before);
        CHECK(vime_caret(s) == actual);
    };
    auto state = [&](std::string_view text, uint32_t pos) {
        CHECK(vime_preedit(s) == text && vime_caret(s) == pos);
    };
    type(s, "nihaoshijie");
    state("nihaoshijie", 11);
    const auto initial = get(s);
    move(UINT32_MAX, 11);
    CHECK(get(s).revision == initial.revision);
    move(2, 2); // immediately before the h of hao
    stale(s, initial);
    CHECK(get(s).text == "你"sv && get(s).consumed == 2);
    CHECK(vime_backspace(s) == VIME_OK);
    state("nhaoshijie", 1);
    type(s, "i");
    state("nihaoshijie", 2);
    move(5, 5);
    CHECK(vime_backspace(s) == VIME_OK);
    state("nihashijie", 4);
    type(s, "i");
    state("nihaishijie", 5);
    CHECK(get(s).text == "你还"sv);
    CHECK(vime_set_range(s, 8) == VIME_OK && get(s).consumed == 5);
    CHECK(vime_set_range(s, 2) == VIME_OK && get(s).consumed == 2);
    move(8, 8);
    CHECK(get(s).consumed == 2);
    CHECK(vime_set_range(s, 0) == VIME_OK && get(s).consumed == 8);
    move(5, 5);
    const auto chosen = get(s);
    CHECK(select(s, chosen).empty());
    state("你还shijie", 8);
    CHECK(vime_restore(s, chosen.revision, "") == VIME_OK);
    state("nihaishijie", 5);
    CHECK(select(s, get(s)).empty());
    move(0, 2);
    CHECK(vime_candidate_count(s) == 0);
    CHECK(vime_backspace(s) == VIME_OUT_OF_RANGE);
    state("你还shijie", 2);
    type(s, "ni");
    state("你还nishijie", 4);
    CHECK(select(s, get(s)).empty());
    state("你还你shijie", 9);
    CHECK(get(s).text == "世界"sv);
    CHECK(select(s, get(s)) == "你还你世界");
    state("", 0);

    type(s, "nihao");
    move(2, 2);
    CHECK(select(s, get(s)).empty());
    state("你hao", 4);
    move(0, 1);
    move(UINT32_MAX, 4);
    for (int i = 0; i < 3; ++i) CHECK(vime_backspace(s) == VIME_OK);
    state("你", 1);
    CHECK(select(s, get(s)) == "你");
    state("", 0);

    type(s, "xi'an");
    move(2, 2);
    CHECK(get(s).consumed == 2); // the separator belongs to the suffix
    CHECK(select(s, get(s)).empty());
    state("西'an", 4);
    CHECK(select(s, get(s)) == "西安");
    type(s, "nihao");
    move(0, 0);
    CHECK(!vime_candidate_count(s));
    type(s, "shi");
    state("shinihao", 3);
    auto old = get(s);
    CHECK(vime_type(s, "a!", 2) == VIME_INVALID_INPUT);
    CHECK(vime_type(s, std::string(128, 'i').data(), 128) == VIME_INVALID_INPUT);
    state("shinihao", 3);
    CHECK(get(s).revision == old.revision);
    vime_reset(s);
    state("", 0);
    type(s, "nihao");
    CHECK(vime_set_range(s, 2) == VIME_OK && select(s, get(s)) == "你");
    state("hao", 3);
    vime_reset(s);
    type(s, "nihaoshijie");
    move(5, 5);
    CHECK(vime_set_range(s, 2) == VIME_OK && select(s, get(s)).empty());
    state("你haoshijie", 10);
    CHECK(vime_chinese_keys(s) == "nihaoshijie"sv);
    vime_reset(s);
    CHECK(vime_set_options(s, VIME_SPELLING | VIME_MIXED_ENGLISH | VIME_FUZZY) == VIME_OK);
    for (auto input : {"niho"sv, "nihaoswift"sv, "zongguo"sv}) {
        type(s, input);
        CHECK(vime_candidate_flags(s, get(s).revision, 0) != 0);
        type(s, "a");
        move(input.size(), input.size());
        for (uint32_t i = 0; i < vime_candidate_count(s); ++i) {
            auto item = get(s, i);
            CHECK(item.consumed <= input.size() && !vime_candidate_flags(s, item.revision, i));
        }
        move(UINT32_MAX, input.size() + 1);
        CHECK(vime_backspace(s) == VIME_OK);
        CHECK(vime_candidate_flags(s, get(s).revision, 0) != 0);
        vime_reset(s);
    }
    vime_session_destroy(s);

    CHECK(vime_session_create(d, VIME_NINE_KEY, &s) == VIME_OK);
    type(s, "64426");
    state("64426", 5);
    move(3, 3);
    CHECK(vime_backspace(s) == VIME_OK);
    state("6426", 2);
    type(s, "4");
    state("64426", 3);
    vime_reset(s);
    CHECK(vime_set_options(s, VIME_DISPLAY_READING) == VIME_OK);
    type(s, "64426");
    state("ni hao", 6);
    CHECK(vime_lock_syllable(s, "ni") == VIME_OK && vime_lock_next(s, "hao") == VIME_OK);
    move(4, 4); // after the first key of hao in the spaced reading
    state("ni hao", 4);
    CHECK(vime_backspace(s) == VIME_OK);
    state("ni26", 2);
    CHECK(vime_locked_syllable(s) == "ni"sv);
    type(s, "4");
    state("ni hao", 4);
    move(6, 6);
    CHECK(vime_lock_next(s, "hao") == VIME_OK);
    CHECK(vime_backspace(s) == VIME_OK && vime_locked_syllable(s) == "ni"sv);
    state("ni hao", 6);
    move(1, 1);
    type(s, "2");
    CHECK(!vime_locked_syllable(s));
    CHECK(vime_backspace(s) == VIME_OK);
    state("ni hao", 1);
    move(3, 3);
    CHECK(get(s).text == "你"sv && get(s).consumed == 2);
    CHECK(select(s, get(s)).empty());
    state("你hao", 4);
    CHECK(select(s, get(s)) == "你好");
    vime_session_destroy(s);

    CHECK(vime_session_create(d, VIME_SHUANGPIN, &s) == VIME_OK);
    move(0, 0);
    type(s, "nihc");
    state("nihc", 4);
    move(3, 2);
    move(UINT32_MAX, 4);
    vime_reset(s);
    CHECK(vime_set_options(s, VIME_DISPLAY_READING) == VIME_OK);
    type(s, "nihc");
    state("ni hao", 6);
    move(4, 3);
    move(5, 6);
    move(1, 0);
    move(5, 6);
    CHECK(vime_backspace(s) == VIME_OK);
    state("nih", 3);
    type(s, "c");
    state("ni hao", 6);
    CHECK(get(s).consumed == 4 && select(s, get(s)) == "你好");
    vime_session_destroy(s);

    CHECK(vime_session_create(d, VIME_SHUANGPIN, &s) == VIME_OK);
    vime_session *other = nullptr;
    CHECK(vime_session_create(d, VIME_SHUANGPIN, &other) == VIME_OK);
    CHECK(vime_set_options(s, VIME_DISPLAY_READING) == VIME_OK);
    for (auto [name, keys] : std::vector<std::pair<const char *, std::string_view>>{
        {"flypy", "nihc"}, {"ziranma", "nihk"}, {"mspy", "nihk"},
        {"sogou", "nihk"}, {"abc", "nihk"}, {"pyjj", "nihd"}}) {
        vime_reset(s);
        CHECK(vime_set_shuangpin(s, name) == VIME_OK);
        CHECK(vime_set_shuangpin(s, "unknown") == VIME_UNSUPPORTED);
        type(s, keys);
        state("ni hao", 6);
        CHECK(vime_set_shuangpin(s, "") == VIME_INVALID_ARGUMENT);
        CHECK(get(s).cost == 1 && get(s).consumed == 4);
        move(4, 3);
        move(5, 6);
        CHECK(select(s, get(s)) == "你好");
        CHECK(vime_reconvert(s, "你好") == VIME_OK);
        CHECK(keys == vime_chinese_keys(s));
        CHECK(select(s, get(s)) == "你好");
    }
    type(other, "nihc");
    CHECK(select(other, get(other)) == "你好");
    vime_session_destroy(other);
    CHECK(vime_set_shuangpin(s, "") == VIME_OK);
    type(s, "nihc");
    CHECK(select(s, get(s)) == "你好");
    vime_session_destroy(s);

    CHECK(vime_session_create(d, VIME_JYUTPING, &s) == VIME_OK);
    CHECK(vime_set_options(s, VIME_DISPLAY_READING | VIME_HOLD_PREFIX) == VIME_OK);
    const char *tone_keys[] = {"v", "x", "q", "vv", "xx", "qq"};
    const char *tones[] = {"詩", "史", "試", "時", "市", "事"};
    for (int i = 0; i < 6; ++i) {
        const std::string numeric = "si" + std::to_string(i + 1);
        for (auto keys : {numeric, std::string("si") + tone_keys[i]}) {
            vime_reset(s);
            type(s, keys);
            CHECK(vime_preedit(s) == numeric && vime_caret(s) == 3);
            CHECK(vime_candidate_count(s) == 1 && get(s).consumed == keys.size());
            CHECK(select(s, get(s)) == tones[i]);
        }
    }
    type(s, "neixxhoux");
    state("nei5 hou2", 9);
    CHECK(get(s).consumed == 9 && get(s).text == "你好"sv);
    move(3, 4);
    CHECK(get(s).text == "你"sv && get(s).consumed == 5);
    CHECK(select(s, get(s)).empty());
    state("你hou2", 5);
    move(0, 1);
    move(UINT32_MAX, 5);
    CHECK(select(s, get(s)) == "你好");
    type(s, "nei5hou2");
    CHECK(get(s).consumed == 8 && get(s).text == "你好"sv);
    vime_reset(s);
    type(s, "nei5hou");
    CHECK(get(s).consumed == 7 && get(s).text == "你好"sv);
    vime_reset(s);
    type(s, "sixx");
    CHECK(vime_backspace(s) == VIME_OK);
    state("si2", 3);
    CHECK(get(s).text == "史"sv);
    CHECK(vime_backspace(s) == VIME_OK && vime_candidate_count(s) == 6);
    vime_reset(s);
    type(s, "nei2");
    CHECK(!vime_candidate_count(s));
    vime_session_destroy(s);

    struct Example { uint32_t layout; const char *keys; const char *insert; uint32_t index; };
    for (auto item : {Example{VIME_BOPOMOFO, "ㄋㄧˇㄏㄠˇ", "ˇ", 3},
                      Example{VIME_CANGJIE, "onf", "f", 3}, Example{VIME_QUICK, "of", "f", 2},
                      Example{VIME_WUBI, "wqi", "i", 3}, Example{VIME_JYUTPING, "neihou", "i", 3}}) {
        CHECK(vime_session_create(d, item.layout, &s) == VIME_OK);
        type(s, item.keys);
        const auto end = vime_caret(s);
        move(1, 0);
        move(2, item.index);
        CHECK(vime_backspace(s) == VIME_OK && vime_caret(s) == item.index - 1);
        type(s, item.insert);
        state(item.keys, item.index);
        move(end, end);
        CHECK(vime_candidate_count(s) > 0);
        vime_session_destroy(s);
    }
    CHECK(vime_session_create(d, VIME_JA, &s) == VIME_OK);
    type(s, "かな");
    CHECK(vime_set_caret(s, 0) == VIME_UNSUPPORTED && !vime_chinese_keys(s));
    state("かな", 2);
    vime_session_destroy(s);
    CHECK(vime_session_create(d, VIME_ROMAJI, &s) == VIME_OK);
    type(s, "kyou");
    CHECK(vime_set_caret(s, 1) == VIME_UNSUPPORTED);
    state("きょう", 3);
    vime_session_destroy(s);
}

static void chinese_stage3(vime_dictionary *d) {
    vime_session *s = nullptr;
    auto has_text = [&](std::string_view target, uint32_t limit = 8) {
        const uint32_t n = std::min(vime_candidate_count(s), limit);
        for (uint32_t i = 0; i < n; ++i)
            if (get(s, i).text == target) return true;
        return false;
    };

    // 1. Two-edit fuzzy (retroflex + nasal): "sanhai" -> "上海", and "'" separator ("ri'fa" -> "理发").
    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    CHECK(vime_set_options(s, VIME_FUZZY_RETROFLEX | VIME_FUZZY_NASAL | VIME_FUZZY_INITIALS) == VIME_OK);
    type(s, "sanhai");
    CHECK(has_text("上海"));
    vime_reset(s);
    type(s, "ri'fa");
    CHECK(has_text("理发"));
    vime_session_destroy(s);

    // 2. 2D vertical QWERTY neighbors ("whijie" -> "世界", "njhao" -> "你好") + last char never dropped.
    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    CHECK(vime_set_options(s, VIME_SPELLING | VIME_INITIALS | VIME_MIXED_ENGLISH) == VIME_OK);
    type(s, "whijie");
    CHECK(has_text("世界"));
    vime_reset(s);
    type(s, "njhao");
    CHECK(has_text("你好"));
    vime_reset(s);
    // Regression guard: "nihaoo", "niaho", "niho", "nihap" still rank "你好" first as VIME_SPELLING.
    for (const auto &typo : {"nihaoo"sv, "niaho"sv, "niho"sv, "nihap"sv}) {
        type(s, typo);
        auto top = get(s);
        CHECK((vime_candidate_flags(s, top.revision, 0) & VIME_SPELLING) && top.text == "你好"sv);
        vime_reset(s);
    }

    // 3. CamelCase & OOV lowercase mixed-English ("nihaoiPhone", "nihaovimeshijie").
    type(s, "nihaoiPhone");
    CHECK(get(s).text == "你好iPhone"sv);
    vime_reset(s);
    type(s, "nihaovimeshijie");
    CHECK(get(s).text == "你好vime世界"sv);
    vime_session_destroy(s);

    // 4. Held-prefix unhold on vime_backspace + homophones with syllable lock + Bopomofo breaks.
    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    CHECK(vime_set_options(s, VIME_HOLD_PREFIX) == VIME_OK);
    type(s, "nihao");
    CHECK(vime_set_range(s, 2) == VIME_OK);
    CHECK(select(s, get(s)).empty());
    CHECK(vime_preedit(s) == "你hao"sv && vime_caret(s) == 4);
    for (int i = 0; i < 3; ++i) CHECK(vime_backspace(s) == VIME_OK);
    CHECK(vime_preedit(s) == "你"sv && vime_caret(s) == 1);
    CHECK(vime_backspace(s) == VIME_OK); // unholds held prefix back into "ni"
    CHECK(vime_preedit(s) == "ni"sv && vime_caret(s) == 2 && has_text("你"));
    vime_reset(s);
    type(s, "nihao");
    CHECK(vime_set_range(s, 2) == VIME_OK && select(s, get(s)).empty());
    CHECK(vime_set_caret(s, 1) == VIME_OK && vime_caret(s) == 1); // cursor at 0 inside rest after "你"
    CHECK(vime_backspace(s) == VIME_OUT_OF_RANGE); // keeps held prefix while suffix "hao" remains
    CHECK(vime_preedit(s) == "你hao"sv && vime_caret(s) == 1);
    vime_reset(s);
    // Group 4/6: partial hold on demo ("nihaoma") does not swallow trailing initial m or duplicate 你好.
    CHECK(vime_set_options(s, VIME_HOLD_PREFIX | VIME_SPELLING | VIME_INITIALS | VIME_MIXED_ENGLISH) == VIME_OK);
    type(s, "nihaom");
    for (uint32_t i = 0; i < vime_candidate_count(s); ++i)
        CHECK(!(vime_candidate_flags(s, get(s, i).revision, i) & VIME_SPELLING));
    vime_reset(s);
    type(s, "nihaome");
    CHECK(vime_set_range(s, 5) == VIME_OK);
    CHECK(select(s, get(s)).empty());
    CHECK(vime_preedit(s) == "你好me"sv);
    vime_reset(s);
    // Locking first syllable keeps same-reading homophones/variants available without crashing.
    type(s, "ni");
    CHECK(vime_lock_syllable(s, "ni") == VIME_OK);
    CHECK(has_text("你") && has_text("尼"));
    vime_session_destroy(s);

    // Group 8: Bopomofo syllable breaks isolate each toned syllable.
    CHECK(vime_session_create(d, VIME_BOPOMOFO, &s) == VIME_OK);
    type(s, "ㄋㄧˇ");
    uint32_t gaps[8]{};
    CHECK(vime_syllable_breaks(s, gaps, 8) == 0);
    type(s, "ㄏ");
    CHECK(vime_syllable_breaks(s, gaps, 8) == 1 && gaps[0] == 3);
    type(s, "ㄠˇ");
    CHECK(vime_syllable_breaks(s, gaps, 8) == 1 && gaps[0] == 3);
    vime_session_destroy(s);
}

static void chinese_typo_parity(const vime_dictionary *d) {
    vime_session *s = nullptr;
    auto type = [](vime_session *sess, std::string_view text) {
        CHECK(vime_type(sess, text.data(), text.size()) == VIME_OK);
    };
    auto get = [](vime_session *sess, uint32_t i = 0) {
        vime_candidate c{};
        CHECK(vime_candidate_at(sess, i, &c) == VIME_OK);
        return c;
    };
    auto has_text = [&](std::string_view target) {
        const uint32_t total = vime_candidate_count(s);
        for (uint32_t i = 0; i < total; ++i)
            if (get(s, i).text == target) return true;
        return false;
    };

    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    CHECK(vime_set_options(s, VIME_SPELLING | VIME_INITIALS | VIME_MIXED_ENGLISH) == VIME_OK);

    // 1. Standalone 3-key typo ("hsi") + 2-syllable compound ("hsijie").
    type(s, "hsi");
    CHECK(has_text("世") && has_text("还"));
    CHECK((vime_candidate_flags(s, get(s).revision, 0) & VIME_SPELLING) != 0);
    vime_reset(s);
    type(s, "hsijie");
    CHECK(get(s).text == "世界"sv && (vime_candidate_flags(s, get(s).revision, 0) & VIME_SPELLING));
    vime_reset(s);

    // 2. Length-changing compound typos + vime_syllable_breaks DP alignment.
    uint32_t gaps[8]{};
    type(s, "zhngguo");
    CHECK(get(s).text == "中国"sv && (vime_candidate_flags(s, get(s).revision, 0) & VIME_SPELLING));
    CHECK(vime_syllable_breaks(s, gaps, 8) == 1 && gaps[0] == 4);
    vime_reset(s);
    type(s, "ruanjjian");
    CHECK(get(s).text == "软件"sv && (vime_candidate_flags(s, get(s).revision, 0) & VIME_SPELLING));
    CHECK(vime_syllable_breaks(s, gaps, 8) == 1 && gaps[0] == 4);
    vime_reset(s);

    // 3. Long >14-letter & multi-typo sentence ("shanghaihsijiezhngguo").
    type(s, "shanghaihsijiezhngguo");
    CHECK(get(s).text == "上海世界中国"sv && (vime_candidate_flags(s, get(s).revision, 0) & VIME_SPELLING));
    vime_reset(s);

    // 4. Clean inputs stay free of typo lead candidates.
    for (std::string_view clean : {"zhongg"sv, "nihaom"sv, "shanghaijiaotong"sv}) {
        type(s, clean);
        for (uint32_t i = 0; i < vime_candidate_count(s); ++i)
            CHECK(!(vime_candidate_flags(s, get(s, i).revision, i) & VIME_SPELLING));
        vime_reset(s);
    }

    // Warm the sentence search with edits on either side of the 14-key
    // boundary. A different suffix or option set must not reuse stale scores.
    const auto snapshot = [&](vime_session *session) {
        std::vector<std::tuple<std::string, std::string, uint32_t, uint32_t, uint32_t>> rows;
        const auto count = vime_candidate_count(session);
        for (uint32_t i = 0; i < count; ++i) {
            const auto item = get(session, i);
            rows.emplace_back(item.text, item.reading, item.cost, item.consumed,
                              vime_candidate_flags(session, item.revision, i));
        }
        return rows;
    };
    for (uint32_t opts : {VIME_SPELLING | VIME_INITIALS, VIME_SPELLING | VIME_FUZZY_INITIALS,
                          VIME_SPELLING | VIME_INITIALS}) {
        CHECK(vime_set_options(s, opts) == VIME_OK);
        type(s, "nihaoshijiesh");
        const auto before = snapshot(s);
        for (auto suffix : {"anghai"sv, "anghia"sv, "anghai"sv}) {
            type(s, suffix);
            vime_session *cold = nullptr;
            CHECK(vime_session_create(d, VIME_ZH, &cold) == VIME_OK);
            CHECK(vime_set_options(cold, opts) == VIME_OK);
            type(cold, std::string("nihaoshijiesh") + std::string(suffix));
            CHECK(snapshot(s) == snapshot(cold));
            vime_session_destroy(cold);
            for (size_t i = 0; i < suffix.size(); ++i) CHECK(vime_backspace(s) == VIME_OK);
            CHECK(snapshot(s) == before);
        }
        vime_reset(s);
    }

    // 5. Fuzzy + typo stacked ("niofa" with VIME_FUZZY_INITIALS -> "理发").
    CHECK(vime_set_options(s, VIME_SPELLING | VIME_INITIALS | VIME_FUZZY_INITIALS) == VIME_OK);
    type(s, "niofa");
    CHECK(has_text("理发"));
    vime_session_destroy(s);
}

static void invalid_index(std::vector<uint8_t> bytes, size_t offset) {
    // Check structural validation even with a valid checksum.
    bytes[offset] ^= 1;
    uint32_t hash = 2166136261u;
    for (size_t i = 16; i < bytes.size(); ++i) hash = (hash ^ bytes[i]) * 16777619u;
    for (unsigned i = 0; i < 4; ++i) bytes[12 + i] = uint8_t(hash >> (8 * i));
    vime_dictionary *d = nullptr;
    CHECK(vime_dictionary_open(bytes.data(), bytes.size(), &d) == VIME_BAD_DICTIONARY && !d);
}

int main(int argc, char **argv) {
    CHECK(argc == 2);
    std::ifstream file(argv[1], std::ios::binary);
    std::vector<uint8_t> bytes(std::istreambuf_iterator<char>{file}, {});
    CHECK(!bytes.empty());
    vime_dictionary *d = nullptr;
    for (size_t i = 0; i < bytes.size(); ++i) {
        CHECK(vime_dictionary_open(bytes.data(), i, &d) == VIME_BAD_DICTIONARY && !d);
        bytes[i] ^= 1;
        CHECK(vime_dictionary_open(bytes.data(), bytes.size(), &d) == VIME_BAD_DICTIONARY && !d);
        bytes[i] ^= 1;
    }
    CHECK(vime_dictionary_open(bytes.data(), bytes.size(), &d) == VIME_OK);
    CHECK(c_api_smoke(d));
    CHECK(bytes[9] == 0); // demo fixture has fewer than 256 records
    auto u32 = [&](size_t at) {
        return uint32_t(bytes[at]) | (uint32_t(bytes[at + 1]) << 8) |
               (uint32_t(bytes[at + 2]) << 16) | (uint32_t(bytes[at + 3]) << 24);
    };
    const uint32_t ver = u32(4);
    if (ver == 4) {
        constexpr size_t fixed_hdr = 52 + 3 * 27 * 4;
        const size_t blocks = u32(16), rev = u32(20), pool_sz = u32(24), bpmf_sz = u32(48);
        invalid_index(bytes, fixed_hdr);
        if (rev) invalid_index(bytes, fixed_hdr + 4 * blocks);
        if (pool_sz) invalid_index(bytes, fixed_hdr + 4 * blocks + 3 * rev);
        if (bpmf_sz) invalid_index(bytes, fixed_hdr + 4 * blocks + 3 * rev + pool_sz);
        invalid_index(bytes, fixed_hdr + 4 * blocks + 3 * rev + pool_sz + bpmf_sz);
    } else {
        invalid_index(bytes, 16);
        invalid_index(bytes, 16 + 4 * bytes[8]);
        invalid_index(bytes, 16 + 8 * bytes[8] + 1);
    }
    vime_dictionary *mapped = nullptr;
    CHECK(vime_dictionary_map(argv[1], &mapped) == VIME_OK);
    chinese_layouts(mapped);
    chinese_edits(mapped);
    romaji(mapped);
    japanese_extras(mapped);
    korean(mapped);
    english(mapped);
    carets(mapped);
    chinese_stage3(mapped);
    chinese_long_sentence_prefixes(mapped);
    chinese_typo_parity(mapped);
    vime_dictionary_close(mapped);
    vime_session *zh, *ja;
    CHECK(vime_session_create(d, 0, &zh) == VIME_INVALID_ARGUMENT && !zh);
    CHECK(vime_session_create(d, VIME_ZH, &zh) == VIME_OK);
    CHECK(vime_session_create(d, VIME_JA, &ja) == VIME_OK);
    vime_dictionary_close(d);
    chinese(zh);
    type(ja, "かな");
    stale(ja, get(zh));
    CHECK(vime_preedit(ja) == "かな"sv);
    vime_reset(ja);
    japanese(ja);
    invalid(zh);
    replay(zh);
    vime_session_destroy(ja);
    vime_session_destroy(zh);
}
