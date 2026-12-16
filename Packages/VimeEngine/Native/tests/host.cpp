#include <vime/vime.h>
#include <vime/host.h>
#include "exclusions.hpp"
#include "android_commands.hpp"
#include "presentation.hpp"
#include "rank.hpp"
#include "special.hpp"
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace fs = std::filesystem;

#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)

static void test_matrix_closure(const char *dict_path);
static void test_parity_groups(const char *demo_dict_path, const std::string &dictc_path);
static void test_cross_layer_seams(const std::string &dictc_path);
static void test_wave1_p0(const std::string &dictc_path);
static void test_wave2_a(const std::string &dictc_path);
static void test_wave2_b(const std::string &dictc_path);
static void test_wave2_c(const std::string &dictc_path);
static void test_chinese_typo_parity(const std::string &dictc_path);

static uint64_t revision(const std::string &json) {
    constexpr std::string_view token = "\"revision\":";
    auto at = json.find(token);
    CHECK(at != json.npos);
    return std::stoull(json.substr(at + token.size()));
}

int main(int argc, char **argv) {
    CHECK(argc == 2 || argc == 3);
    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(vime_host_open(argv[1]), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0,
                    uint64_t token = 0, int status = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, token);
        CHECK(raw);
        std::string json = raw;
        // Full pinyin frames space their syllables; the checks below read the
        // letters, and one check further down reads the gaps themselves.
        for (size_t at; (at = json.find("\xE2\x80\x86")) != json.npos;) json.erase(at, 3);
        if (!json.starts_with("{\"status\":" + std::to_string(status) + ","))
            std::cerr << action << " " << arg << " " << value << " -> " << json.substr(0, 300) << '\n';
        CHECK(json.starts_with("{\"status\":" + std::to_string(status) + ","));
        if (status) CHECK(json.find("\"edits\":[]") != json.npos);
        return json;
    };
    auto contains = [](const std::string &s, std::string_view text) { return s.find(text) != s.npos; };
    send("setMode", "", 0, 2);
    send("shuangpinScheme", "flypy");
    send("type", "nihc");
    CHECK(contains(send("select"), "你好"));
    send("shuangpinScheme", "mspy");
    CHECK(contains(send("keyInfo"), "\"k\":\"ao\""));
    send("startInput");
    CHECK(contains(send("type", "nihk"), "你好"));
    send("shuangpinScheme", "pyjj");
    CHECK(contains(send("state"), "ni hao"));
    send("startInput");
    CHECK(contains(send("type", "nihd"), "你好"));
    send("startInput");
    send("setMode", "", 0);
    send("type", "ni");
    send("rankBegin", "", 1000000, 0, 0, 7); // private field
    send("startInput");
    send("privateInput", "", 0);
    auto current = revision(send("type", "ni"));
    send("rankBegin", "", 1000000, 0, current + 1, 5);
    auto batch = send("rankBegin", "", 1000000, 0, current);
    CHECK(contains(batch, "\"rankCount\":2"));
    CHECK(contains(batch, "\"rankCandidates\":[\"你\",\"尼\"]"));
    send("rankFinish", "1,", 0, 0, current, 1);
    auto changed = send("rankFinish", "100,0", 0, 0, current);
    CHECK(revision(changed) != current && contains(changed, "\"candidates\":[{\"text\":\"尼\""));
    send("select", "", 0, 0, current, 5);
    send("clearComposition");
    current = revision(send("type", "ni"));
    send("rankBegin", "", 1000000, 0, current);
    send("setExpanded", "", 1);
    send("setExpanded", "", 0);
    send("rankFinish", "100,0", 0, 0, current, 5);
    send("type", "hao");
    send("setCaret", "", 2);
    send("rankBegin", "", 1000000, 0, 0, 7);
    send("clearComposition");
    send("setMode", "", 0, 7);
    send("type", "si");
    send("rankBegin", "", 1000000, 0, 0, 7);
    send("startInput");
    send("setMode", "", 0);
    send("type", "v");
    send("type", "1234");
    send("type", "。");
    auto money = send("type", "56");
    CHECK(contains(money, "\"preedit\":\"v1234.56\"") && contains(money, "\"caret\":8"));
    CHECK(contains(money, "壹仟贰佰叁拾肆元伍角陆分") && contains(money, "\"text\":\"1234.56\""));
    CHECK(contains(send("backspace"), "壹仟贰佰叁拾肆元伍角整"));
    send("select", "", 0, 0, revision(money), 5);
    send("rankBegin", "", 2000, 0, 0, 7);
    CHECK(contains(send("enter"), "\"insert\":\"1234.5\""));
    send("type", "v");
    send("type", "10005");
    CHECK(contains(send("space"), "\"insert\":\"壹万零伍元整\""));
    send("type", "v");
    send("type", "0");
    send("type", ".");
    send("type", "03");
    CHECK(contains(send("togglePrimaryVariant"), "參分"));
    send("togglePrimaryVariant");
    CHECK(contains(send("select", "", 1), "\"insert\":\"0.03\""));
    send("type", "v");
    send("type", "0");
    send("type", ".");
    send("type", "00");
    CHECK(contains(send("select"), "零元整"));
    send("type", "ni");
    send("type", "123");
    CHECK(contains(send("type", "Ab"), "\"preedit\":\"ni123Ab\""));
    send("deleteStepsBegin");
    CHECK(contains(send("deleteStep", "", -6), "\"deleteTaken\":\"i123Ab\""));
    CHECK(contains(send("deleteStep", "", 1), "\"text\":\"你\""));
    CHECK(contains(send("deleteStep", "", 5), "\"preedit\":\"ni123Ab\""));
    CHECK(contains(send("space"), "\"insert\":\"ni123Ab\""));
    auto beforeTail = revision(send("type", "ni"));
    send("type", "1");
    CHECK(contains(send("backspace"), "\"text\":\"你\""));
    send("select", "", 0, 0, beforeTail, 5);
    send("startInput");
    send("setMode", "", 0, 4);
    send("type", "v");
    CHECK(contains(send("type", "1"), "\"text\":\"v1\""));
    send("startInput");
    send("setMode", "", 0);
    const std::pair<const char *, const char *> sums[] = {
        {"1+1", "2"}, {"1+2*3", "7"}, {"(1+2)*3", "9"}, {"0.1+0.2", "0.3"},
        {"-2*-3", "6"}, {"10/4", "2.5"}, {"200*10%", "20"}, {"50%", "0.5"},
        {"１＋２×（３−１）", "5"}, {"1+1=", "2"}, {".5+.25", "0.75"}, {"1--2", "3"},
        {"0.5*2", "1"}, {"0+1", "1"}, {"10/3", "3.333333333"}, {"1/3", "0.3333333333"},
        {"2/3", "0.6666666667"}, {"1/7000", "0.0001428571429"}, {"100-20-30", "50"},
        {"12/4/3", "1"}, {"123456789*1000", "123456789000"}, {"0.125*2", "0.25"},
        {"total 1+1", "2"}, {"1/3*3", "1"}, {"-1/2+1/2", "0"}, {"合計は 2\t + 3", "5"},
        {"1111111111111111111111111111+1", "1111111111111111111111111112"}
    };
    for (auto [expression, answer] : sums)
        CHECK(contains(send("calculation", expression), std::string("\"result\":\"") + answer + "\""));
    CHECK(contains(send("calculation", "合計は １＋１＝"), "\"equation\":\"１＋１＝2\""));
    for (auto invalid : {"", "123", "1+", "1/0", "(1+2", "1..2+3", "1+1=2", "1e2+1", "1+foo()",
                         "pow(2,3)", "2026-12-03", "138-0013-8000", "010-1234-5678", "12/03", "2026/12/6",
                         "6/12/2026", "２０２６－１２－６", "orderABC1+2", "1+2 ", "3\n2", "10/(1-1)"})
        CHECK(!contains(send("calculation", invalid), "\"result\":"));
    auto deep = std::string(17, '(') + "1+2" + std::string(17, ')');
    CHECK(!contains(send("calculation", deep.c_str()), "\"result\":"));
    send("type", "nihaoshijie");
    // The frame spaces the syllables (ni hao shi jie); offsets count the gaps.
    const auto gap = std::string("\xE2\x80\x86");
    CHECK(contains(vime_host_send(host.get(), "moveCaret", 0, 0, "", 0),
                   "\"preedit\":\"ni" + gap + "hao" + gap + "shi" + gap + "jie\""));
    send("moveCaret", "", 6);
    send("deleteStepsBegin");
    auto step = send("deleteStep", "", -2);
    auto plain = [&](std::string text) {
        for (size_t at; (at = text.find(gap)) != text.npos;) text.erase(at, gap.size());
        return text;
    };
    CHECK(contains(plain(step), "\"preedit\":\"nihshijie\"") && contains(step, "\"deleteTaken\":\"ao\""));
    CHECK(contains(plain(send("deleteStep", "", 1)), "\"preedit\":\"nihashijie\""));
    CHECK(contains(send("deleteStep", "", 1), "\"caret\":6"));
    send("startInput");
    CHECK(contains(send("deleteStep", "", 1), "\"preedit\":\"\""));
    send("type", "ni");
    send("deleteStepsBegin");
    CHECK(contains(send("deleteStep", "", -100), "\"preedit\":\"\""));
    CHECK(contains(send("deleteStep", "", 100), "\"preedit\":\"ni\""));
    send("clearComposition");
    send("setMode", "", 0, 1);
    send("type", "64426");
    send("chooseSyllable", "mi");
    send("deleteStepsBegin");
    auto unlocked = send("deleteStep", "", -1);
    CHECK(contains(unlocked, "\"deleteTaken\":\"\"") && contains(unlocked, "\"text\":\"你好\""));
    auto relocked = send("deleteStep", "", 1);
    CHECK(contains(relocked, "\"lockedSyllables\":\"mi\""));
    CHECK(contains(relocked, "\"syllable\":\"hao\""));
    auto picked_both = send("chooseSyllable", "hao");
    CHECK(contains(picked_both, "\"lockedSyllables\":\"mi hao\""));
    CHECK(contains(picked_both, "\"syllables\":[]"));
    CHECK(!contains(picked_both, "\"text\":\"你好\""));
    CHECK(contains(send("backspace"), "\"lockedSyllables\":\"mi\""));
    auto all_open = send("backspace");
    CHECK(!contains(all_open, "\"lockedSyllables\"") && contains(all_open, "\"syllable\":\"ni\""));
    send("chooseSyllable", "ni");
    send("chooseSyllable", "hao");
    CHECK(contains(send("select"), "\"insert\":\"你好\""));
    send("startInput");
    CHECK(contains(send("setMode", "", 1), "\"convertsNumbers\":true"));
    CHECK(contains(send("type", "123"), "\"numberForms\":[\"百二十三\",\"一二三\",\"壱百弐拾参\"]"));
    send("clearComposition");
    CHECK(contains(send("type", "０0７"), "\"numberForms\":[\"〇〇七\"]"));
    send("clearComposition");
    CHECK(contains(send("type", "0"), "\"numberForms\":[\"〇\",\"零\"]"));
    send("clearComposition");
    CHECK(contains(send("type", "10000000000000000000"), "\"千京\""));
    CHECK(!contains(send("type", "0"), "\"numberForms\""));
    send("clearComposition");
    send("type", "kyou");
    send("deleteStepsBegin");
    CHECK(contains(send("deleteStep", "", -1), "\"preedit\":\"きょ\""));
    CHECK(contains(send("deleteStep", "", 1), "\"preedit\":\"きょう\""));
    send("startInput");
    send("setMode", "", 2);
    send("type", "ㅎㅏㄴㄱㅡㄹ");
    send("deleteStepsBegin");
    CHECK(contains(send("deleteStep", "", -1), "\"preedit\":\"한그\""));
    CHECK(contains(send("deleteStep", "", 1), "\"preedit\":\"한글\""));
    send("startInput");
    send("setMode", "", 0);
    auto panels = send("catalogs");
    CHECK(contains(panels, "\"symbols\":[{\"name\":\"常用\",\"items\":[\"，\",\"。\""));
    CHECK(contains(panels, "\"👍\":[\"👍\",\"👍🏻\""));
    CHECK(contains(panels, "\"🇹🇼\""));
    send("configure", "", VIME_PREF_REGION_CN);
    CHECK(!contains(send("catalogs"), "\"🇹🇼\""));
    auto keys = send("keyInfo");
    CHECK(contains(keys, "\"v\":[\"ü\",\"ǖ\",\"ǘ\",\"ǚ\",\"ǜ\"]"));
    CHECK(contains(keys, "\"m\":\"……\""));
    CHECK(contains(send("keyInfo", "", 1), "\"m\":\"*\""));
    send("setMode", "", 0, 7);
    CHECK(contains(send("type", "5"), "\"insert\":\"5\""));
    send("type", "neixx");
    CHECK(contains(send("type", "hou2"), "\"preedit\":\"nei5 hou2\""));
    CHECK(contains(send("select"), "\"insert\":\"你好\""));
    send("setMode", "", 0, 4);
    CHECK(contains(send("keyInfo"), "\"x\":\"難\""));
    send("setMode", "", 0, 6);
    CHECK(contains(send("keyInfo"), "\"x\":\"纟\""));
    send("setMode", "", 2);
    CHECK(contains(send("keyInfo"), "\"q\":[\"ㅂ\",\"ㅃ\"]"));
    send("setMode", "", 1);
    send("configure", "", VIME_PREF_JA_COMMA | VIME_PREF_JA_PERIOD);
    CHECK(contains(send("keyInfo"), "\"comma\":\"，\""));
    CHECK(contains(send("kanaPunctuation", "", 1), "\"insert\":\"．\""));
    send("setMode", "", 0);
    send("configure", "", VIME_PREF_RETROFLEX | VIME_PREF_TRADITIONAL_LAYOUTS);
    CHECK(contains(send("type", "zongguo"), "\"text\":\"中国\""));
    send("moveCaret", "", 3);
    auto pending = send("configure", "", VIME_PREF_TRADITIONAL_LAYOUTS);
    CHECK(contains(pending, "\"caret\":3") && contains(pending, "\"preedit\":\"zongguo\""));
    send("clearComposition");
    {
        // Without fuzzy initials 中国 comes only as a typo correction.
        auto frame = send("type", "zongguo");
        auto at = frame.find("\"text\":\"中国\"");
        CHECK(at == frame.npos || frame.substr(at, frame.find('}', at) - at).find("\"correction\":true") != frame.npos);
    }
    send("clearComposition");
    CHECK(contains(send("setMode", "", 0, 3), "\"traditional\":true"));
    CHECK(contains(send("setMode", "", 0, 0), "\"traditional\":false"));
    send("selectionReading", "你好", 0, 0, 0, 7);
    send("privateInput", "", 0);
    CHECK(contains(send("selectionReading", "你好"), "\"reading\":\"ni hao\""));
    CHECK(contains(send("state"), "\"composing\":false"));
    CHECK(contains(send("selectionReading", "你好", 1), "\"preedit\":\"nihao\""));
    send("restoreSelection", "你号", 0, 0, 0, 5);
    CHECK(contains(send("restoreSelection", "你好"), "\"insert\":\"你好\""));
    send("restoreSelection", "你好", 0, 0, 0, 5);
    send("selectionReading", "你好", 1);
    send("backspace");
    // Editing the reading keeps 原文 until the input ends.
    CHECK(contains(send("restoreSelection", "你好"), "\"insert\":\"你好\""));
    // A selection the dictionary does not know reads as the platform did:
    // its simplified text, then its pinyin; 原文 stays the selection.
    send("selectionReading", "㐀㐁", 1, 0, 0, 3);
    send("selectionFallback", "你好\t");
    CHECK(contains(send("selectionReading", "㐀㐁", 1), "\"reading\":\"ni hao\""));
    CHECK(contains(send("restoreSelection", "㐀㐁"), "\"insert\":\"㐀㐁\""));
    send("selectionFallback", "\tni hao");
    auto spelled = send("selectionReading", "㐀㐁", 1);
    CHECK(contains(spelled, "\"text\":\"你好\""));
    CHECK(contains(send("restoreSelection", "㐀㐁"), "\"insert\":\"㐀㐁\""));
    send("startInput");
    send("type", "nihao");
    auto page = send("expandedCandidates", "", 1);
    CHECK(contains(page, "\"text\":\"你好\""));
    CHECK(!contains(page, "\"text\":\"你\""));
    CHECK(contains(page, "\"canSplit\":true"));
    send("selectExpanded", "", 1, 0, 0, 5);
    CHECK(contains(send("candidateActions", "expanded"), "\"characters\":[\"你\",\"好\"]"));
    send("chooseCharacter", "expanded:1x", 0, 0, 0, 1);
    send("chooseCharacter", "expanded:2", 0, 0, 0, 4);
    auto emoji = send("emojiSearch", "NEKO");
    CHECK(contains(emoji, "\"reading\":\"ねこ\"") && contains(emoji, "\"results\":[\"🐈\"]"));
    CHECK(revision(emoji) == revision(page));
    CHECK(contains(send("emojiSearch", ""), "\"results\":[]"));
    CHECK(contains(send("chooseCharacter", "expanded:1"), "\"insert\":\"好\""));
    CHECK(contains(send("state"), "\"composing\":false"));
    send("type", "nihao");
    send("expandedCandidates", "", 300);
    send("setExpanded", "", 0);
    send("selectExpanded", "", 0, 0, 0, 5);
    send("expandedCandidates", "", 300);
    send("type", "shijie");
    send("selectExpanded", "", 0, 0, 0, 5);
    send("chooseCharacter", "expanded:0", 0, 0, 0, 5);
    send("setCaret", "", 6); // ni hao|, counting the gap after ni
    CHECK(contains(send("candidateActions"), "\"characters\":[]"));
    send("select");
    // The rest after chosen words is a whole word again, as the old session.
    auto rest = send("candidateActions");
    if (!contains(rest, "\"characters\":[\"")) std::cerr << rest.substr(0, 400) << '\n';
    CHECK(contains(rest, "\"characters\":[\""));
    CHECK(contains(send("enter"), "\"insert\":\"你好shijie\""));
    send("type", "nihao");
    send("expandedCandidates", "", 300);
    CHECK(contains(send("selectExpanded"), "\"insert\":\"你好\""));
    CHECK(contains(send("type", "nihaoshijie"), "\"caret\":14")); // three gaps
    auto initial = revision(send("state"));
    send("moveCaret", "", 6);
    send("select", "", 0, 0, initial, 5);
    send("backspace");
    auto corrected = send("type", "i");
    CHECK(contains(corrected, "\"text\":\"你还\""));
    CHECK(contains(send("select", "", 0, 0, revision(corrected)), "\"preedit\":\"你还shijie\""));
    CHECK(contains(send("setCaret"), "\"caret\":2"));
    CHECK(contains(send("type", "a"), "\"preedit\":\"你还ashijie\""));
    send("startInput");
    auto ni = revision(send("type", "ni"));
    CHECK(contains(send("select", "", 0, 0, ni), "\"insert\":\"你\""));
    send("restore", "尼", 0, 0, ni, 5);
    CHECK(contains(send("restore", "你", 0, 0, ni), "\"delete\":1"));
    CHECK(contains(send("state"), "\"preedit\":\"ni\""));
    auto stale = revision(send("state"));
    send("privateInput", "", 0);
    send("type", "ni");
    send("select", "", 0, 0, stale, 5);
    CHECK(contains(send("setMode", "", 1), "\"insert\":\"你\""));
    CHECK(contains(send("kana", "", 1), "\"preedit\":\"か\""));
    CHECK(contains(send("kanaModifier"), "\"preedit\":\"が\""));
    send("clearComposition");
    // The pad as the old one: ↶ keeps the toggle open, → ends it, and with
    // nothing open and nothing typed → moves the caret.
    send("kana", "", 0); send("kana", "", 0);
    send("kanaUndo");
    CHECK(contains(send("kana", "", 0), "\"preedit\":\"い\""));
    send("kanaAdvance");
    CHECK(contains(send("kana", "", 0), "\"preedit\":\"いあ\""));
    send("clearComposition");
    CHECK(contains(send("kanaAdvance"), "\"edits\":[{\"move\":1}]"));
    CHECK(contains(send("type", "kanahenkann"), "\"range\":\"かなへんかん｜\""));
    CHECK(contains(send("adjustRange", "", -1), "\"range\":\"かな｜へんかん\""));
    CHECK(contains(send("space"), "\"preedit\":\"仮名へんかん\""));
    CHECK(contains(send("adjustRange", "", 1), "\"range\":\"かなへ｜んかん\""));
    CHECK(contains(send("adjustRange"), "\"range\":\"かなへんかん｜\""));
    send("adjustRange", "", -1);
    CHECK(contains(send("select"), "\"preedit\":\"へんかん\""));
    send("clearComposition");
    send("type", "kanahenkan");
    send("adjustRange", "", -1);
    CHECK(contains(send("space"), "\"preedit\":\"仮名へんかn\""));
    // Return in a narrowed range commits that part only, as the old session.
    auto narrowed = send("enter");
    if (!contains(narrowed, "\"edits\":[{\"insert\":\"仮名\"}]")) std::cerr << narrowed.substr(0, 300) << '\n';
    CHECK(contains(narrowed, "\"edits\":[{\"insert\":\"仮名\"}]") && contains(narrowed, "\"composing\":true"));
    send("clearComposition");
    send("setDate", "", 20261214);
    auto entire = send("type", "kyouha");
    auto scope = send("setRange", "", 4);
    CHECK(contains(scope, "\"range\":\"きょう｜は\"") && contains(scope, "\"text\":\"ｷｮｳ\""));
    send("select", "", 2, 0, revision(entire), 5);
    auto date_part = send("select", "", 2, 0, revision(scope));
    CHECK(contains(date_part, "\"insert\":\"2026年12月14日\"") && contains(date_part, "\"preedit\":\"は\""));
    send("clearComposition");
    send("type", "5kirode");
    scope = send("setRange", "", 5);
    CHECK(contains(scope, "\"text\":\"5kg\""));
    auto distance = send("select", "", 0, 0, revision(scope));
    CHECK(contains(distance, "\"insert\":\"5km\"") && contains(distance, "\"preedit\":\"で\""));
    send("clearComposition");
    send("setDate");
    send("type", "kyou");
    CHECK(contains(send("adjustRange", "", -1), "\"range\":\"きょ｜う\""));
    CHECK(contains(send("adjustRange", "", -1), "\"range\":\"きょ｜う\""));
    CHECK(contains(send("adjustRange", "", 1), "\"range\":\"きょう｜\""));
    send("clearComposition");
    send("type", "kana");
    send("space");
    CHECK(contains(send("enter"), "\"insert\":\"仮名\""));
    send("privateInput", "", 0);
    CHECK(contains(send("selectionReading", "仮名", 1), "\"preedit\":\"かな\""));
    CHECK(contains(send("enter"), "\"reconvert\":\"かな\""));
    send("reconvertCommit", "", 0, 0, 0, 5);
    send("setLeftContext", "仮名");
    CHECK(contains(send("reconvertCommit"), "\"delete\":2"));
    CHECK(contains(send("state"), "\"preedit\":\"かな\""));
    send("select");
    send("setLeftContext", "別の入力");
    send("reconvertCommit", "", 0, 0, 0, 5);
    send("setMode", "", 2);
    send("type", "ㅎㅏㄴㄱㅡㄹ");
    CHECK(contains(send("backspace"), "\"preedit\":\"한그\""));
    auto korean = revision(send("state"));
    CHECK(contains(send("englishWord", "HEL"), "\"completions\":[\"HELLO\"]"));
    CHECK(contains(send("englishWord", "Hel"), "\"completions\":[\"Hello\"]"));
    CHECK(contains(send("englishWord", "cat"), "\"emoji\":[\"🐈\"]"));
    CHECK(contains(send("englishWord", "ca"), "\"emoji\":[]"));
    CHECK(contains(send("englishWord", "Dont"), "\"contraction\":\"Don't\""));
    CHECK(contains(send("contraction", "DONT"), "\"contraction\":\"DON'T\""));
    CHECK(contains(send("contraction", "i"), "\"contraction\":\"I\""));
    CHECK(contains(send("contraction", "im"), "\"contraction\":\"I'm\""));
    for (auto word : {"cant", "its", "were", "ill", "I", "i'm", "dont!"})
        CHECK(!contains(send("contraction", word), "\"contraction\""));
    CHECK(revision(send("state")) == korean);
    CHECK(contains(send("toggleEnglish"), "\"insert\":\"한그\""));
    auto typed = send("type", "hel");
    CHECK(contains(typed, "\"insert\":\"hel\""));
    CHECK(contains(typed, "\"text\":\"hello\""));
    send("setLeftContext", "elsewhere");
    send("select", "", 0, 0, revision(typed), 5);
    CHECK(contains(send("insertLiteral", "𠮷\"\\\n"), "\"insert\":\"𠮷\\\"\\\\\\u000a\""));
    send("setMode", "", 2, 1);
    CHECK(contains(send("cheonjiin", "ㄱ"), "\"preedit\":\"ㄱ\""));
    CHECK(contains(send("cheonjiin", "ㄱ"), "\"preedit\":\"ㅋ\""));
    CHECK(contains(send("cheonjiinNext"), "\"edits\":[]"));
    CHECK(contains(send("cheonjiin", "ㄱ"), "\"preedit\":\"ㅋㄱ\""));
    CHECK(contains(send("cheonjiinPunctuation"), "\"edits\":[{\"insert\":\"ㅋㄱ\"},{\"insert\":\".\"}]"));
    for (auto mark : {",", "?", "!", "."}) {
        auto next = send("cheonjiinPunctuation");
        CHECK(contains(next, std::string("\"edits\":[{\"delete\":1},{\"insert\":\"") + mark + "\"}]"));
    }
    CHECK(contains(send("cheonjiinNext"), "\"edits\":[]"));
    CHECK(contains(send("cheonjiinNext"), "\"move\":1"));
    send("cheonjiinPunctuation");
    send("hostChanged", "other");
    CHECK(contains(send("cheonjiinPunctuation"), "\"edits\":[{\"insert\":\".\"}]"));
    send("startInput");
    CHECK(contains(send("cheonjiinPunctuation"), "\"edits\":[{\"insert\":\".\"}]"));
    send("startInput");
    send("setMode", "", 0);
    send("privateInput", "", 0);
    auto learning = revision(send("type", "ni"));
    auto chosen = send("select", "", 1, 0, learning);
    CHECK(contains(chosen, "\"learningRevision\":" + std::to_string(learning)));
    send("acknowledge", "0", 0, 0, learning, 1);
    send("acknowledge", "1:2x", 0, 0, 0, 1);
    send("acknowledge", "1", 0, 0, learning + 1, 5);
    CHECK(!contains(send("acknowledge", "1", 0, 0, learning), "learningRevision"));
    send("acknowledge", "2", 0, 0, learning, 5);
    send("restore", "尼", 0, 0, learning);
    CHECK(contains(send("state"), "\"candidates\":[{\"text\":\"你\""));
    learning = revision(send("state"));
    send("select", "", 1, 0, learning);
    send("acknowledge", (std::to_string(learning) + ":18446744073709551615").c_str());
    send("setMode", "", 1);
    send("setMode", "", 0);
    CHECK(contains(send("type", "ni"), "\"candidates\":[{\"text\":\"尼\""));
    send("startInput");
    CHECK(contains(send("type", "ni"), "\"candidates\":[{\"text\":\"你\""));
    CHECK(!contains(send("select"), "learningRevision"));
    send("acknowledge", "3", 0, 0, learning, 7);
    send("privateInput", "", 0);
    send("type", "ni");
    auto learned_page = send("expandedCandidates", "", 1);
    CHECK(contains(learned_page, "\"forgetText\":\"尼\""));
    CHECK(!contains(learned_page, "\"canSplit\":true"));
    CHECK(contains(send("candidateActions", "expanded"), "\"forget\":\"尼\""));
    CHECK(contains(send("forgetCandidate", "expanded"), "\"candidates\":[{\"text\":\"你\""));
    send("forgetCandidate", "expanded", 0, 0, 0, 5);
    send("forgetCandidate", "", 0, 0, 0, 7);
    send("select");
    send("startInput");
    send("privateInput", "", 0);
    send("acknowledge", "4", 0, 0, learning, 5);
    auto previous_frame = revision(send("type", "ni"));
    auto new_frame = revision(send("type", "hao"));
    send("rankFreeze", std::to_string(previous_frame).c_str(), 0, 0, 0, VIME_STALE);
    send("select", std::to_string(previous_frame).c_str(), 0, 0, 0, VIME_STALE);
    send("select", "0", 0, 0, 0, VIME_INVALID_ARGUMENT);
    send("rankFreeze", std::to_string(new_frame).c_str());
    send("select", std::to_string(new_frame).c_str());
    send("rejectLearning", std::to_string(new_frame).c_str());
    send("acknowledge", "5", 0, 0, new_frame, VIME_STALE);
    send("startInput");
    send("privateInput", "", 0);
    auto grid = revision(send("type", "ni"));
    send("expandedCandidates", "", 2);
    send("selectExpanded", std::to_string(grid).c_str());
    send("hostChanged", "another field");
    send("acknowledge", "6", 0, 0, grid, VIME_STALE);
    for (int i = 0; i < 128; ++i) {
        send("startInput");
        send("setMode", "", 0);
        auto before = revision(send("type", "ni"));
        CHECK(revision(send("handleMemoryPressure")) == before);
        send("startInput");
        send("select", "", 0, 0, before, 5);
        CHECK(contains(send("state"), "\"edits\":[]"));
    }

    // Leading pinyin syllable column: repeated picks preserve options, fuzzy
    // corrections are exposed, and shuangpin suppresses the column.
    send("startInput");
    send("setMode", "", 0, 0);
    auto xian = send("type", "xianren");
    CHECK(contains(xian, "\"syllables\":[\"xian\",\"xia\",\"xi\""));
    CHECK(contains(xian, "\"syllable\":\"xian\""));
    auto pick_xi = send("chooseSyllable", "xi");
    CHECK(contains(pick_xi, "\"syllables\":[\"xian\",\"xia\",\"xi\""));
    CHECK(contains(pick_xi, "\"preedit\":\"xi'anren\""));
    auto pick_xia = send("chooseSyllable", "xia");
    CHECK(contains(pick_xia, "\"syllables\":[\"xian\",\"xia\",\"xi\""));
    CHECK(contains(pick_xia, "\"preedit\":\"xia'nren\""));
    send("clearComposition");
    auto zifu = send("type", "zifu");
    CHECK(contains(zifu, "\"correctedSyllables\":[") && contains(zifu, "\"zhi\""));
    auto zhi_pick = send("chooseSyllable", "zhi");
    CHECK(contains(zhi_pick, "\"preedit\":\"zhi'fu\""));
    auto original_spelling = send("backspace");
    CHECK(contains(original_spelling, "\"preedit\":\"zifu\"") && !contains(original_spelling, "\"lockedSyllables\""));
    send("setCaret", "", 0);
    auto at_start = send("backspace");
    CHECK(contains(at_start, "\"edits\":[]") && contains(at_start, "\"preedit\":\"zifu\""));
    send("clearComposition");
    send("setMode", "", 0, 2);
    CHECK(contains(send("type", "xianren"), "\"syllables\":[]"));
    send("clearComposition");

    // Chinese special date/time conversions (suppressed when caret is mid-word).
    send("setMode", "", 0, 0);
    auto rq = send("type", "rq");
    CHECK(contains(rq, "年") && contains(rq, "月") && contains(rq, "日"));
    send("moveCaret", "", 1);
    CHECK(!contains(send("state"), "年"));
    send("clearComposition");
    CHECK(contains(send("type", "sj"), ":"));
    send("clearComposition");

    // Without live conversion Return and confirm commit the kana as typed;
    // a conversion chosen with Space commits its candidate.
    send("setMode", "", 1);
    send("type", "kyou");
    CHECK(contains(send("enter"), "\"insert\":\"きょう\""));
    send("type", "kyou");
    CHECK(contains(send("confirm"), "\"insert\":\"きょう\""));
    send("type", "kyou");
    send("space");
    CHECK(contains(send("enter"), "\"insert\":\"今日\""));

    // Katakana mode: the preedit, the first candidate and Return are katakana.
    CHECK(contains(send("togglePrimaryVariant"), "\"mode\":\"ア\""));
    auto kata = send("type", "kyou");
    CHECK(contains(kata, "\"preedit\":\"キョウ\"") && contains(kata, "\"candidates\":[{\"text\":\"キョウ\""));
    CHECK(contains(send("enter"), "\"insert\":\"キョウ\""));
    send("type", "ka");
    CHECK(contains(send("replaceLastKana", "が"), "\"preedit\":\"ガ\""));
    send("clearComposition");
    CHECK(contains(send("togglePrimaryVariant"), "\"mode\":\"あ\""));
    send("type", "tu");
    CHECK(contains(send("replaceLastKana", "っ"), "\"preedit\":\"っ\""));
    send("clearComposition");

    // The system's text replacements and contact names, for the whole input.
    send("systemLexicon", "r\tyx\tme@example.com\nc\tnihao\t倪浩\nj\tおつ\tお疲れ様です\n");
    auto otsu = send("type", "otu");
    CHECK(contains(otsu, "\"candidates\":[{\"text\":\"お疲れ様です\""));
    CHECK(contains(send("enter"), "\"insert\":\"おつ\""));
    send("setMode", "", 0, 0);
    auto yx = send("type", "yx");
    CHECK(contains(yx, "\"candidates\":[{\"text\":\"me@example.com\""));
    CHECK(contains(send("select", "", 0, 0, revision(yx)), "\"insert\":\"me@example.com\""));
    auto name = send("type", "nihao");
    CHECK(contains(name, "\"text\":\"倪浩\"") && !contains(name, "\"candidates\":[{\"text\":\"倪浩\""));
    send("clearComposition");
    send("setMode", "", 0, 2);
    send("shuangpinScheme", "flypy");
    CHECK(contains(send("type", "nihc"), "\"text\":\"倪浩\""));
    send("clearComposition");
    send("setMode", "", 0, 0);
    send("systemLexicon", "");
    CHECK(!contains(send("type", "yx"), "me@example.com"));
    send("clearComposition");
    // A selection reopens in any Chinese layout.
    send("privateInput", "", 0);
    for (int layout : {0, 1, 2}) {
        send("setMode", "", 0, layout);
        std::string reopened = vime_host_send(host.get(), "selectionReading", 1, 0, "你好", 0);
        CHECK(contains(reopened, "\"text\":\"你好\""));
        CHECK(contains(send("space"), "\"insert\":\"你好\""));
    }
    send("setMode", "", 0, 0);

    // Emoji candidates come in the skin tone last chosen for them.
    send("emojiTones", "👋\t👋🏽\n");
    auto toned = send("type", "nihao");
    CHECK(contains(toned, "\"text\":\"👋🏽\"") && !contains(toned, "\"text\":\"👋\""));
    send("clearComposition");
    send("emojiTones", "");

    // The client's model may replace the next-word list after a commit.
    send("configure", "", VIME_PREF_SUGGESTIONS);
    auto nihao = send("type", "nihao");
    auto committed = send("select", "", 0, 0, revision(nihao));
    auto replaced = send("setSuggestions", "各地\n朋友\n各地", 0, 0, revision(committed));
    CHECK(contains(replaced, "\"candidates\":[{\"text\":\"各地\"") && contains(replaced, "\"text\":\"朋友\""));
    auto again = send("setSuggestions", "朋友\n各地", 0, 0, revision(replaced));
    send("setSuggestions", "旧的", 0, 0, revision(replaced), VIME_STALE);
    CHECK(contains(send("select", "", 0, 0, revision(again)), "\"insert\":\"朋友\""));
    send("clearComposition");

    // DIFF-001: Toggling to English while composing holds Chinese/Japanese
    // composition and candidates, commits raw keys on subsequent typing or
    // toggle-back, and suppresses English completions on that initial word.
    send("startInput");
    send("setMode", "", 0, 0);
    send("type", "nihao");
    auto zh_held = send("toggleEnglish");
    CHECK(contains(zh_held, "\"edits\":[]") && contains(zh_held, "\"language\":\"english\"") &&
          contains(zh_held, "\"composing\":true") && contains(zh_held, "\"comma\":\",\"") &&
          contains(zh_held, "\"period\":\".\"") && contains(zh_held, "\"text\":\"你好\""));
    auto zh_break = send("type", "A");
    CHECK(contains(zh_break, "\"edits\":[{\"insert\":\"nihao\"},{\"insert\":\"A\"}]") &&
          contains(zh_break, "\"composing\":false") && contains(zh_break, "\"candidates\":[]") &&
          contains(zh_break, "\"suppressEnglish\":true"));
    auto zh_sup = send("type", "b");
    CHECK(contains(zh_sup, "\"edits\":[{\"insert\":\"b\"}]") &&
          contains(zh_sup, "\"suppressEnglish\":true") && contains(zh_sup, "\"candidates\":[]"));
    auto zh_sp = send("space");
    CHECK(contains(zh_sp, "\"edits\":[{\"insert\":\" \"}]") && !contains(zh_sp, "\"suppressEnglish\":true"));
    auto zh_back = send("toggleEnglish");
    CHECK(contains(zh_back, "\"edits\":[]") && contains(zh_back, "\"language\":\"chinese\"") &&
          contains(zh_back, "\"comma\":\"，\""));

    send("type", "nihao");
    CHECK(contains(send("toggleEnglish"), "\"edits\":[]"));
    auto zh_bs = send("backspace");
    CHECK(contains(zh_bs, "\"composing\":true") && contains(zh_bs, "\"preedit\":\"niha\"") &&
          contains(zh_bs, "\"language\":\"english\""));
    send("clearComposition");
    CHECK(contains(send("state"), "\"language\":\"english\"") && contains(send("state"), "\"composing\":false"));
    CHECK(contains(send("toggleEnglish"), "\"language\":\"chinese\""));
    send("type", "ni");
    CHECK(contains(send("toggleEnglish"), "\"edits\":[]"));
    auto zh_space_commit = send("space");
    CHECK(contains(zh_space_commit, "\"insert\":\"你\"") && contains(zh_space_commit, "\"composing\":false") &&
          contains(zh_space_commit, "\"language\":\"english\""));

    CHECK(contains(send("toggleEnglish"), "\"language\":\"chinese\""));
    send("type", "nihao");
    CHECK(contains(send("toggleEnglish"), "\"edits\":[]"));
    auto zh_enter_raw = send("enter");
    CHECK(contains(zh_enter_raw, "\"edits\":[{\"insert\":\"nihao\"}]") &&
          contains(zh_enter_raw, "\"composing\":false") && contains(zh_enter_raw, "\"language\":\"english\""));

    CHECK(contains(send("toggleEnglish"), "\"language\":\"chinese\""));
    send("type", "nihao");
    CHECK(contains(send("toggleEnglish"), "\"edits\":[]"));
    auto zh_round_trip = send("toggleEnglish");
    CHECK(contains(zh_round_trip, "\"edits\":[{\"insert\":\"nihao\"}]") &&
          contains(zh_round_trip, "\"composing\":false") && contains(zh_round_trip, "\"language\":\"chinese\"") &&
          contains(zh_round_trip, "\"candidates\":[]"));

    send("type", "ni");
    send("type", "123");
    auto tail_en = send("toggleEnglish");
    CHECK(contains(tail_en, "\"edits\":[]") && contains(tail_en, "\"language\":\"english\"") &&
          contains(tail_en, "\"preedit\":\"ni123\""));
    auto tail_back = send("toggleEnglish");
    CHECK(contains(tail_back, "\"edits\":[{\"insert\":\"ni123\"}]") &&
          contains(tail_back, "\"language\":\"chinese\"") && contains(tail_back, "\"composing\":false"));

    send("setMode", "", 1);
    send("type", "kanahenkann");
    send("adjustRange", "", -1);
    auto ja_held = send("toggleEnglish");
    CHECK(contains(ja_held, "\"edits\":[]") && contains(ja_held, "\"language\":\"english\"") &&
          contains(ja_held, "\"composing\":true") && contains(ja_held, "\"comma\":\",\"") &&
          contains(ja_held, "\"preedit\":\"かなへんかん\"") && contains(ja_held, "\"range\":\"かな｜へんかん\""));
    CHECK(contains(send("keyInfo"), "\"comma\":\",\""));
    auto ja_back = send("togglePrimaryVariant");
    CHECK(contains(ja_back, "\"edits\":[{\"insert\":\"kanahenkann\"}]") &&
          contains(ja_back, "\"language\":\"japanese\"") && contains(ja_back, "\"composing\":false") &&
          contains(ja_back, "\"comma\":\"、\""));
    send("type", "nihonn");
    CHECK(contains(send("toggleEnglish"), "\"edits\":[]"));
    auto ja_sp_commit = send("space");
    CHECK(contains(ja_sp_commit, "\"insert\":\"日本\"") && contains(ja_sp_commit, "\"composing\":false") &&
          contains(ja_sp_commit, "\"language\":\"english\""));

    // DIFF-002: confirm keeps learningRevision, reconvert, and suggestions;
    // insertLiteral clears post-commit suggestions and undo-conversion state.
    send("startInput");
    send("setMode", "", 0, 0);
    send("privateInput", "", 0);
    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_UNDO_CONVERSION);
    auto ni_pre = revision(send("type", "ni"));
    auto zh_conf = send("confirm");
    CHECK(contains(zh_conf, "\"insert\":\"你\"") &&
          contains(zh_conf, "\"learningRevision\":" + std::to_string(ni_pre)));
    send("acknowledge", "7", 0, 0, ni_pre);
    send("type", "ni");
    auto zh_lit = send("insertLiteral", "，");
    CHECK(contains(zh_lit, "\"edits\":[{\"insert\":\"你\"},{\"insert\":\"，\"}]") &&
          contains(zh_lit, "\"candidates\":[]") && !contains(zh_lit, "\"learningRevision\""));

    send("setMode", "", 1);
    send("type", "nihonn");
    send("space");
    auto ja_rev = revision(send("state"));
    auto ja_conf = send("confirm");
    CHECK(contains(ja_conf, "\"insert\":\"日本\"") &&
          contains(ja_conf, "\"reconvert\":\"にほん\"") &&
          contains(ja_conf, "\"learningRevision\":" + std::to_string(ja_rev)));
    send("setLeftContext", "日本");
    CHECK(contains(send("reconvertCommit"), "\"delete\":2"));
    CHECK(contains(send("state"), "\"preedit\":\"にほん\""));

    // DIFF-003 & DIFF-004: Cangjie/Quick render radical glyphs in preedit while
    // Enter commits raw ASCII, and Space with 0 candidates is a no-op in shapes.
    send("startInput");
    send("setMode", "", 0, 4);
    auto cj = send("type", "onf");
    CHECK(contains(cj, "\"preedit\":\"人弓火\"") && contains(cj, "\"text\":\"你\""));
    CHECK(contains(send("enter"), "\"insert\":\"onf\""));
    auto cj_empty = send("type", "xxxx");
    CHECK(contains(cj_empty, "\"preedit\":\"難難難難\"") && contains(cj_empty, "\"candidates\":[]"));
    auto cj_sp = send("space");
    CHECK(contains(cj_sp, "\"edits\":[]") && contains(cj_sp, "\"composing\":true"));

    send("clearComposition");
    send("setMode", "", 0, 5);
    auto qk = send("type", "of");
    CHECK(contains(qk, "\"preedit\":\"人火\"") && contains(qk, "\"text\":\"你\""));
    send("clearComposition");
    send("type", "xxxx");
    auto qk_sp = send("space");
    CHECK(contains(qk_sp, "\"edits\":[]") && contains(qk_sp, "\"composing\":true"));

    // DIFF-005: Jyutping Return commits shown tone-digit reading.
    send("startInput");
    send("setMode", "", 0, 7);
    send("type", "neixx");
    send("type", "hou2");
    CHECK(contains(send("enter"), "\"insert\":\"nei5hou2\""));

    // DIFF-009: Japanese punctuation & apostrophe stay composable in preedit.
    send("startInput");
    send("privateInput", "", 0);
    send("setMode", "", 1);
    send("setLiveConversion", "", 0);
    send("type", "hai");
    CHECK(contains(send("type", "，"), "\"preedit\":\"はい，\""));
    CHECK(contains(send("enter"), "\"edits\":[{\"insert\":\"はい，\"}]"));
    send("type", "sou");
    CHECK(contains(send("type", "、"), "\"preedit\":\"そう、\""));
    CHECK(contains(send("enter"), "\"edits\":[{\"insert\":\"そう、\"}]"));
    CHECK(contains(send("type", "ka'"), "\"preedit\":\"か'\""));
    CHECK(contains(send("enter"), "\"edits\":[{\"insert\":\"か'\"}]"));
    CHECK(contains(send("type", "kan'"), "\"preedit\":\"かん\""));
    CHECK(contains(send("backspace"), "\"preedit\":\"か\""));
    send("clearComposition");
    auto ja_punc = send("type", "kyouha、");
    CHECK(contains(ja_punc, "\"preedit\":\"きょうは、\"") && contains(ja_punc, "\"text\":\"今日は、\""));
    CHECK(contains(send("enter"), "\"edits\":[{\"insert\":\"きょうは、\"}]"));

    // DIFF-010 & DIFF-029: Live conversion sync parity & non-live Enter semantics.
    auto kyou_off = send("type", "kyou");
    CHECK(contains(kyou_off, "\"preedit\":\"きょう\"") && contains(kyou_off, "\"space\":\"変換\""));
    auto kyou_off_ent = send("enter");
    CHECK(contains(kyou_off_ent, "\"insert\":\"きょう\"") && !contains(kyou_off_ent, "\"reconvert\"") &&
          !contains(kyou_off_ent, "\"learningRevision\""));
    send("type", "kan");
    send("adjustRange", "", 0);
    auto kan_ent = send("enter");
    CHECK(contains(kan_ent, "\"insert\":\"かん\"") && contains(kan_ent, "\"composing\":false"));
    send("type", "gakk");
    auto gakk_ent = send("enter");
    CHECK(contains(gakk_ent, "\"insert\":\"がっk\"") && !contains(gakk_ent, "\"learningRevision\""));

    // Segmented conversion without pressing Space first keeps the remainder composing.
    send("type", "kanahenkann");
    CHECK(contains(send("adjustRange", "", -1), "\"range\":\"かな｜へんかん\""));
    auto seg_ent = send("enter");
    CHECK(contains(seg_ent, "\"edits\":[{\"insert\":\"仮名\"}]") && contains(seg_ent, "\"preedit\":\"へんかん\"") &&
          contains(seg_ent, "\"composing\":true"));
    send("clearComposition");

    send("setLiveConversion", "", 1);
    auto kyou_live = send("type", "kyou");
    CHECK(contains(kyou_live, "\"preedit\":\"今日\"") && contains(kyou_live, "\"space\":\"次候補\"") &&
          contains(kyou_live, "\"candidates\":[{\"text\":\"今日\""));
    auto live_ent = send("enter");
    CHECK(contains(live_ent, "\"insert\":\"今日\"") && contains(live_ent, "\"reconvert\":\"きょう\""));
    send("setLeftContext", "今日");
    CHECK(contains(send("reconvertCommit"), "\"preedit\":\"今日\""));
    CHECK(contains(send("enter"), "\"insert\":\"今日\""));

    send("type", "kyou");
    auto sp1 = send("space");
    CHECK(contains(sp1, "\"preedit\":\"京\"") && contains(sp1, "\"space\":\"次候補\""));
    CHECK(contains(send("backspace"), "\"preedit\":\"今日\""));
    send("space");
    auto typed_after_sp = send("type", "ha");
    CHECK(contains(typed_after_sp, "\"edits\":[{\"insert\":\"京\"}]") && contains(typed_after_sp, "\"preedit\":\"は\""));
    send("clearComposition");

    CHECK(contains(send("type", "nihon"), "\"preedit\":\"日本\""));
    CHECK(contains(send("enter"), "\"insert\":\"日本\""));
    send("type", "nihon");
    auto live_k = send("type", "k");
    CHECK(contains(live_k, "\"preedit\":\"日本k\"") && contains(live_k, "\"space\":\"変換\""));
    auto live_k_ent = send("enter");
    CHECK(contains(live_k_ent, "\"insert\":\"日本k\"") && !contains(live_k_ent, "\"reconvert\""));
    auto gakk_live = send("type", "gakk");
    CHECK(contains(gakk_live, "\"preedit\":\"がっk\"") && contains(gakk_live, "\"space\":\"変換\"") &&
          contains(gakk_live, "\"text\":\"学校\"") && contains(gakk_live, "\"suggestion\":true"));
    auto gakk_sp = send("space");
    CHECK(contains(gakk_sp, "\"preedit\":\"学校\"") && contains(gakk_sp, "\"selected\":true") &&
          contains(gakk_sp, "\"text\":\"学校\",\"reading\":\"がっこう\",\"consumed\":4,\"flags\":" +
                   std::to_string(VIME_COMPLETION) + ",\"suggestion\":true,\"selected\":true"));
    send("backspace");
    CHECK(contains(send("enter"), "\"insert\":\"がっk\""));

    send("togglePrimaryVariant");
    auto kata_live = send("type", "kyou");
    CHECK(contains(kata_live, "\"preedit\":\"キョウ\"") && contains(kata_live, "\"space\":\"変換\""));
    CHECK(contains(send("enter"), "\"insert\":\"キョウ\""));
    send("togglePrimaryVariant");

    send("type", "kyou");
    CHECK(contains(send("setLiveConversion", "", 0), "\"preedit\":\"きょう\""));
    send("clearComposition");

    // DIFF-036: Cheonjiin dangling ㆍ strokes strip on Space / Enter / insertLiteral.
    send("startInput");
    send("setMode", "", 2, 1);
    send("cheonjiin", "ㆍ");
    auto dot_sp = send("space");
    CHECK(contains(dot_sp, "\"edits\":[{\"insert\":\" \"}]") && contains(dot_sp, "\"composing\":false"));
    send("cheonjiin", "ㆍ");
    auto dot_lit = send("insertLiteral", ".");
    CHECK(contains(dot_lit, "\"edits\":[{\"insert\":\".\"}]") && !contains(dot_lit, "\"insert\":\"ㆍ\""));
    send("cheonjiin", "ㆍ");
    CHECK(contains(send("enter"), "\"edits\":[{\"return\":true}]"));
    send("cheonjiin", "ㅅ");
    send("cheonjiin", "ㅅ");
    send("cheonjiin", "ㅣ");
    send("cheonjiin", "ㆍ");
    send("cheonjiin", "ㄴ");
    send("cheonjiin", "ㄱ");
    send("cheonjiin", "ㆍ");
    CHECK(contains(send("backspace"), "\"preedit\":\"한ㄱ\""));
    CHECK(contains(send("backspace"), "\"preedit\":\"한\""));
    CHECK(contains(send("space"), "\"edits\":[{\"insert\":\"한 \"}]"));
    send("cheonjiin", "ㅅ");
    send("cheonjiin", "ㅅ");
    send("cheonjiin", "ㅣ");
    send("cheonjiin", "ㆍ");
    send("cheonjiin", "ㄴ");
    send("cheonjiin", "ㄱ");
    send("cheonjiin", "ㆍ");
    CHECK(contains(send("insertLiteral", "."), "\"edits\":[{\"insert\":\"한ㄱ\"},{\"insert\":\".\"}]"));

    // Stage 2: Shuangpin initials/mixed-English, Wubi z-reverse, Quick non-sentence, Full-Pinyin r/l fuzzy & zhg.
    send("startInput");
    send("setMode", "", 0, 2);
    send("shuangpinScheme", "flypy");
    auto sp_abbr = send("type", "nih");
    CHECK(contains(sp_abbr, "\"preedit\":\"ni h\"") && contains(sp_abbr, "\"text\":\"你好\""));
    send("clearComposition");
    auto sp_en = send("type", "swift");
    CHECK(contains(sp_en, "\"preedit\":\"swift\"") && contains(sp_en, "\"candidates\":[{\"text\":\"Swift\""));

    send("startInput");
    send("setMode", "", 0, 6);
    auto wb_z = send("type", "z");
    CHECK(contains(wb_z, "\"candidates\":[]"));
    CHECK(contains(send("space"), "\"edits\":[]") && contains(send("space"), "\"composing\":true"));
    auto wb_zni = send("type", "ni");
    CHECK(contains(wb_zni, "\"preedit\":\"zni\"") && contains(wb_zni, "\"text\":\"你\"") &&
          contains(wb_zni, "\"note\":\"wqi\""));
    CHECK(contains(send("space"), "\"insert\":\"你\""));

    send("startInput");
    send("setMode", "", 0, 5);
    auto qk_ns = send("type", "ofof");
    CHECK(contains(qk_ns, "\"candidates\":[]"));
    CHECK(contains(send("space"), "\"edits\":[]") && contains(send("space"), "\"composing\":true"));
    CHECK(contains(send("enter"), "\"insert\":\"ofof\""));

    send("startInput");
    send("setMode", "", 0, 0);
    auto py_zhg = send("type", "zhg");
    CHECK(contains(py_zhg, "\"text\":\"中国\""));
    send("clearComposition");
    send("configure", "", 128); // VIME_PREF_INITIALS (includes r/l)
    auto py_rl = send("type", "rifa");
    CHECK(contains(py_rl, "\"text\":\"理发\""));
    send("configure", "", 8);

    // Stage 3: Negative feedback demotion threshold (1.2 undo < 1.4, +1.0 skip >= 1.4), self-healing.
    send("startInput");
    send("privateInput", "", 0);
    send("setMode", "", 0, 0);
    auto nf0 = send("type", "nihao");
    CHECK(contains(nf0, "\"candidates\":[{\"text\":\"你好\""));
    CHECK(contains(send("select", "", 0), "\"insert\":\"你好\""));
    send("backspace"); // +1.2 undoWeight (< 1.4 threshold -> still #0)
    auto nf1 = send("type", "nihao");
    CHECK(contains(nf1, "\"candidates\":[{\"text\":\"你好\""));
    CHECK(contains(send("select", "", 1), "\"insert\":")); // +1.0 skipWeight on "你好" -> 2.2 >= 1.4
    auto nf2 = send("type", "nihao");
    CHECK(!contains(nf2, "\"candidates\":[{\"text\":\"你好\"") && contains(nf2, "\"text\":\"你好\""));
    // Explicit re-pick at its demoted index clears the penalty.
    const auto hello_pos = nf2.find("\"text\":\"你好\"");
    CHECK(hello_pos != nf2.npos);
    uint32_t hello_idx = 0;
    for (size_t p = 0; (p = nf2.find("\"text\":\"", p)) < hello_pos; p += 8) ++hello_idx;
    CHECK(hello_idx >= 1);
    CHECK(contains(send("select", "", int(hello_idx)), "\"insert\":\"你好\""));
    auto nf4 = send("type", "nihao");
    CHECK(contains(nf4, "\"candidates\":[{\"text\":\"你好\""));
    send("configure", "", 8);

    // Stage 4: Japanese number form order & VIME_PREF_NO_JA_NUMBERS.
    send("startInput");
    send("setMode", "", 1, 0);
    send("configure", "", 0);
    auto ja_num = send("type", "123");
    auto pos_kanji = ja_num.find("\"百二十三\"");
    auto pos_reading = ja_num.find("\"一二三\"");
    CHECK(pos_kanji != std::string::npos && pos_reading != std::string::npos && pos_kanji < pos_reading);
    send("clearComposition");
    send("configure", "", VIME_PREF_NO_JA_NUMBERS);
    auto ja_no_num = send("type", "123");
    CHECK(!contains(ja_no_num, "\"百二十三\"") && !contains(ja_no_num, "\"一二三\""));

    // Stage 4: VIME_MIXED_ENGLISH decoupled from VIME_PREF_KATAKANA; replaceLastKana preserves prefix.
    send("startInput");
    send("setMode", "", 1, 0);
    send("configure", "", 0);
    CHECK(contains(send("type", "GitHubha"), "\"text\":\"GitHubは\""));
    send("clearComposition");
    send("type", "be-toka");
    CHECK(contains(send("replaceLastKana", "が"), "\"preedit\":\"べーとが\""));
    send("clearComposition");
    send("type", "ATka");
    CHECK(contains(send("replaceLastKana", "が"), "\"preedit\":\"ATが\""));

    // Stage 4: PinyinKanjiLookup keeps raw Latin preedit, 1-letter backspace, Enter raw commit, clears on empty.
    send("startInput");
    send("setMode", "", 1, 0);
    send("configure", "", VIME_PREF_PINYIN_KANJI | VIME_PREF_LIVE);
    auto pk = send("type", "tushuguan");
    CHECK(contains(pk, "\"preedit\":\"tushuguan\"") && contains(pk, "\"text\":\"図書館\""));
    auto pk_bs = send("backspace");
    CHECK(contains(pk_bs, "\"preedit\":\"tushugua\""));
    for (int i = 0; i < 8; ++i) send("backspace");
    CHECK(contains(send("type", "ka"), "\"preedit\":\"か\""));
    send("clearComposition");
    send("type", "tushuguan");
    CHECK(contains(send("enter"), "\"insert\":\"tushuguan\""));
    send("configure", "", 0);
    test_matrix_closure(argv[1]);
    std::string dictc = argc >= 3 ? std::string(argv[2])
                                  : (fs::path(argv[0]).parent_path() / "vime-dictc").string();
    CHECK(fs::exists(dictc));
    test_parity_groups(argv[1], dictc);
    test_cross_layer_seams(dictc);
    test_wave1_p0(dictc);
    test_wave2_a(dictc);
    test_wave2_b(dictc);
    test_wave2_c(dictc);
    test_chinese_typo_parity(dictc);
}

static uint64_t json_u64(const std::string &json, std::string_view key) {
    auto at = json.find(key);
    CHECK(at != json.npos);
    return std::stoull(json.substr(at + key.size()));
}

static void test_matrix_closure(const char *dict_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_matrix_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    const fs::path store_path = dir / "personal.vusr";
    {
        vime_store *raw = nullptr;
        CHECK(vime_store_open(store_path.c_str(), &raw) == VIME_OK);
        vime_user_event seed[] = {
            {1, VIME_CANGJIE, VIME_REGISTERED, "onfd", "onfd", "你好", 1},
            {2, VIME_QUICK, VIME_REGISTERED, "off", "off", "你好", 1},
            {3, VIME_WUBI, VIME_REGISTERED, "wqq", "wqq", "你好", 1}
        };
        uint32_t applied = 0;
        CHECK(vime_store_apply(raw, seed, 3, &applied) == VIME_OK && applied == 3);
        vime_store_close(raw);
    }

    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open_with_store(dict_path, nullptr, store_path.c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0,
                    uint64_t token = 0, int status = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, token);
        CHECK(raw);
        std::string json = raw;
        CHECK(json.starts_with("{\"status\":" + std::to_string(status) + ","));
        return json;
    };
    auto contains = [](const std::string &s, std::string_view text) { return s.find(text) != s.npos; };

    send("startInput");
    send("privateInput", "", 0);
    send("configure", "", VIME_PREF_TRADITIONAL_LAYOUTS);

    // 1. DIFF-014 syncUserDictionary & clearLearning.
    send("syncUserDictionary", "hai an\t海岸\t11111111-2222-4333-8444-555555555555\n", 0);
    CHECK(contains(send("type", "haian"), "\"text\":\"海岸\""));
    send("clearComposition");
    CHECK(contains(send("type", "ha"), "\"text\":\"海岸\""));
    send("clearComposition");
    send("syncUserDictionary", "ほしねこ\t星猫\tword\nおつ\tお疲れ様です\tshortcut\n", 1);
    send("setMode", "", 1, 0);
    CHECK(contains(send("type", "hoshineko"), "\"text\":\"星猫\""));
    send("clearComposition");
    CHECK(contains(send("type", "otsu"), "\"text\":\"お疲れ様です\""));
    send("clearComposition");
    send("syncUserDictionary", "", 1);
    CHECK(!contains(send("type", "otsu"), "\"text\":\"お疲れ様です\""));
    send("clearComposition");

    send("setMode", "", 0, 0);
    send("type", "ni");
    auto pick_ni = send("select", "", 1);
    send("acknowledge", "101", 0, 0, json_u64(pick_ni, "\"learningRevision\":"));
    CHECK(contains(send("type", "ni"), "\"candidates\":[{\"text\":\"尼\""));
    send("clearComposition");
    send("clearLearning", "forget\tzh\tni\t尼");
    CHECK(contains(send("type", "ni"), "\"candidates\":[{\"text\":\"你\""));
    send("clearComposition");
    send("type", "ni");
    pick_ni = send("select", "", 1);
    send("acknowledge", "102", 0, 0, json_u64(pick_ni, "\"learningRevision\":"));

    send("setMode", "", 2, 0);
    send("type", "ㅎㅏㄴㄱㅡㄹㅂㅏㅇㅣㅁㅣ");
    auto pick_ko = send("space");
    send("acknowledge", "103", 0, 0, json_u64(pick_ko, "\"learningRevision\":"));
    CHECK(contains(send("type", "ㅎㅏㄴ"), "\"text\":\"한글바이미\""));
    send("clearComposition");
    send("clearLearning", "zh");
    CHECK(contains(send("type", "ㅎㅏㄴ"), "\"text\":\"한글바이미\""));
    send("clearComposition");
    send("setMode", "", 0, 0);
    CHECK(contains(send("type", "ni"), "\"candidates\":[{\"text\":\"你\""));
    send("clearComposition");
    send("clearLearning", "all");
    send("setMode", "", 2, 0);
    CHECK(!contains(send("type", "ㅎㅏㄴ"), "\"text\":\"한글바이미\""));
    send("clearComposition");

    // 2. Choose-character across all 8 Chinese layouts (with clean scripts disabled/set).
    send("configure", "", 0);
    send("shuangpinScheme", "flypy");
    struct ChooseCharCase { int layout; const char *keys; const char *offset; const char *expected; };
    const ChooseCharCase choose_cases[] = {
        {0, "nihao", "1", "好"}, {1, "64426", "0", "你"}, {2, "nihc", "1", "好"},
        {3, "ㄋㄧˇㄏㄠˇ", "0", "你"}, {4, "onfd", "1", "好"}, {5, "off", "0", "你"},
        {6, "wqq", "1", "好"}, {7, "neihou", "0", "你"}
    };
    for (const auto &c : choose_cases) {
        send("setMode", "", 0, c.layout);
        send("type", c.keys);
        CHECK(contains(send("candidateActions"), "\"characters\":[\"你\",\"好\"]"));
        CHECK(contains(send("chooseCharacter", c.offset), std::string("\"insert\":\"") + c.expected + "\""));
    }

    // 3. Delete-steps & moveCaret (syllable/code boundary snap) across Bopomofo, Cangjie, Quick, Wubi, Jyutping.
    struct EditCase { int layout; const char *keys; int snap_in; int caret; const char *retype_key; const char *del_pre; const char *rest_pre; };
    const EditCase edit_cases[] = {
        {3, "ㄋㄧˇㄏㄠˇ", 2, 3, "ˇ", "ㄋㄧˇ\xE2\x80\x86ㄏㄠ", "ㄋㄧˇ\xE2\x80\x86ㄏㄠˇ"},
        {4, "onf", 2, 3, "f", "人弓", "人弓火"},
        {5, "of", 1, 0, "f", "人", "人火"},
        {6, "wqi", 2, 3, "i", "wq", "wqi"},
        {7, "neihou", 2, 3, "i", "nei ho", "nei hou"}
    };
    for (const auto &e : edit_cases) {
        send("setMode", "", 0, e.layout);
        send("type", e.keys);
        CHECK(contains(send("moveCaret", "", e.snap_in), std::string("\"caret\":") + std::to_string(e.caret)));
        const int edit_at = e.layout == 5 ? 2 : e.caret;
        CHECK(contains(send("moveCaret", "", edit_at), std::string("\"caret\":") + std::to_string(edit_at)));
        send("backspace");
        send("type", e.retype_key);
        CHECK(contains(send("state"), std::string("\"preedit\":\"") + e.rest_pre + "\""));
        send("moveCaret", "", 99);
        send("deleteStepsBegin");
        CHECK(contains(send("deleteStep", "", -1), std::string("\"preedit\":\"") + e.del_pre + "\""));
        CHECK(contains(send("deleteStep", "", 1), std::string("\"preedit\":\"") + e.rest_pre + "\""));
        send("clearComposition");
    }

    // 4. Shuangpin mixed-English & keyed uppercase fallback, plus Korean shifted jamo.
    send("setMode", "", 0, 2);
    CHECK(contains(send("type", "swift"), "\"text\":\"Swift\""));
    CHECK(contains(send("insertLiteral", "N"), "\"insert\":\"N\""));
    send("type", "N", 0, 0, 0, VIME_INVALID_INPUT);
    send("setMode", "", 2, 0);
    CHECK(contains(send("keyInfo"), "\"q\":[\"ㅂ\",\"ㅃ\"]"));
    CHECK(contains(send("type", "ㅃㅏ"), "\"preedit\":\"빠\""));
    send("clearComposition");
    CHECK(contains(send("type", "ㄲㅏ"), "\"preedit\":\"까\""));
    send("clearComposition");
    CHECK(contains(send("type", "ㄲㅒ"), "\"composing\":true"));
    send("clearComposition");

    // 5. English direct tap punctuation/digits + glide space + 8-layout selectionReading check.
    send("setMode", "", 0, 0);
    send("toggleEnglish");
    CHECK(contains(send("type", "hel"), "\"insert\":\"hel\""));
    CHECK(contains(send("insertLiteral", "1"), "\"insert\":\"1\""));
    CHECK(contains(send("type", "world"), "\"insert\":\"world\""));
    send("toggleEnglish");
    for (int l : {0, 1, 2, 3, 7}) {
        send("setMode", "", 0, l);
        CHECK(contains(send("selectionReading", "你好", 1), "\"reading\":\"ni hao\""));
        CHECK(contains(send("state"), "\"composing\":true"));
        send("clearComposition");
    }
    for (int l : {4, 5, 6}) {
        send("setMode", "", 0, l);
        CHECK(contains(send("selectionReading", "你", 1), "\"reading\":\"ni\""));
        CHECK(contains(send("state"), "\"composing\":true"));
        send("clearComposition");
    }
    {
        vime_dictionary *raw_dict = nullptr;
        vime_session *en = nullptr;
        CHECK(vime_dictionary_map(dict_path, &raw_dict) == VIME_OK);
        CHECK(vime_session_create(raw_dict, VIME_ENGLISH, &en) == VIME_OK);
        vime_dictionary_close(raw_dict);
        vime_point path[]{{5.5f, 1}, {2, 0}, {8.5f, 1}, {8.5f, 1}, {8, 0}};
        CHECK(vime_glide(en, path, 5, nullptr) == VIME_OK);
        const char *committed = nullptr;
        vime_candidate first{};
        CHECK(vime_candidate_at(en, 0, &first) == VIME_OK);
        CHECK(vime_select(en, first.revision, 0, &committed) == VIME_OK);
        CHECK(vime_glide_needs_space(committed) == 1);
        vime_session_destroy(en);
    }

    // 6. Legacy regression assertions: trailing-n space/backspace/stale, and memory pressure mid-conversion.
    send("setMode", "", 1, 0);
    send("configure", "", 0);
    send("type", "ka");
    send("type", "n");
    auto s1 = send("space");
    auto rev1 = json_u64(s1, "\"revision\":");
    auto s2 = send("space");
    CHECK(contains(s2, "\"selected\":true") && json_u64(s2, "\"revision\":") == rev1);
    send("backspace");
    CHECK(contains(send("type", "a"), "\"preedit\":\"かな\""));
    send("select", "", 0, 0, rev1, VIME_STALE);
    CHECK(contains(send("enter"), "\"insert\":\"かな\""));

    send("type", "kanahenkann");
    send("adjustRange", "", -1);
    auto before_mp = send("space");
    auto mp_rev = json_u64(before_mp, "\"revision\":");
    auto after_mp = send("handleMemoryPressure");
    CHECK(contains(after_mp, "\"selected\":true") && contains(after_mp, "\"preedit\":\"仮名へんかん\"") &&
          json_u64(after_mp, "\"revision\":") == mp_rev);
    send("clearComposition");

    // 7. Idempotent bulk learning event import (importEvents) matching vime-user --snapshot.
    {
        send("importEvents", "BAD-HEADER\n", 0, 0, 0, VIME_INVALID_INPUT);
        const std::string stream =
            "VIME-EVENTS\t1\n"
            "9223372036854775809\t1\t2048\t8\tziming\tzi ming\t子明\n"
            "9223372036854775810\t2\t2048\t5\tにほん\tにほん\t二本\n"
            "9223372036854775811\t21\t2048\t4\t한글\tㅎㅏㄴㄱㅡㄹ\t한글\n";
        auto first = send("importEvents", stream.c_str());
        CHECK(contains(first, "\"imported\":3") && contains(first, "\"skipped\":0"));
        auto replay = send("importEvents", stream.c_str());
        CHECK(contains(replay, "\"imported\":0") && contains(replay, "\"skipped\":3"));
        // Verify imported Japanese learned entry is immediately visible in candidates.
        send("setMode", "", 1, 0);
        send("configure", "", 0);
        auto ja_hit = send("type", "nihonn");
        CHECK(contains(ja_hit, "\"text\":\"二本\""));
        send("clearComposition");
        send("setMode", "", 0, 0);
        auto zh_hit = send("type", "ziming");
        CHECK(contains(zh_hit, "\"text\":\"子明\""));
        send("clearComposition");
    }

    fs::remove_all(dir);
}

static void test_parity_groups(const char *demo_dict_path, const std::string &dictc_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_parity_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    const fs::path tsv = dir / "parity.tsv";
    const fs::path vdict = dir / "parity.vdict";
    {
        std::ofstream out(tsv);
        out << "# language\treading\ttext\tcost\n"
            // Chinese core + Group 4/5/6/7 fixtures
            << "zh\tni\t你\t2\n"
            << "zh\tni\t尼\t8\n"
            << "zh\thao\t好\t3\n"
            << "zh\tma\t吗\t2\n"
            << "zh\ta\t啊\t4\n"
            << "zh\tni hao\t你好\t1\n"
            << "zh\tni hao ma\t你好吗\t3\n"
            << "initials\tni hao ma\t你好吗\t2\tn h m\n"
            << "zh\tzhong\t中\t1\n"
            << "zh\tguo\t国\t2\n"
            << "zh\tzhong guo\t中国\t1\n"
            << "initials\tzhong guo\t中国\t1\tz g\n"
            << "zh\tjin tian\t今天\t2\n"
            << "zh\tyong\t用\t2\n"
            << "zh\tda zi\t打字\t3\n"
            << "zh\then hao yong\t很好用\t3\n"
            << "zh\two\t我\t1\n"
            << "zh\txie zuo ye\t写作业\t4\n"
            << "zh\tshen me\t什么\t2\n"
            << "zh\tshuo\t说\t4\n"
            << "zh\two xiang shuo\t我想说\t3\n"
            << "zh\txiang\t想\t4\n"
            << "zh\txian zai\t现在\t3\n"
            << "zh\two xian zai\t我现在\t3\n"
            << "zh\two zheng zai\t我正在\t3\n"
            << "zh\tce shi\t测试\t3\n"
            << "zh\tlai\t来\t4\n"
            << "zh\tshi shi\t试试\t4\n"
            << "zh\tzhe ge\t这个\t3\n"
            << "zh\tzui xin\t最新\t4\n"
            << "zh\tde\t的\t1\n"
            << "zh\two xian zai lai shi shi zhe ge zui xin de\t我现在来试试这个最新的\t1\n"
            << "zh\thai you\t还有\t4\n"
            << "zh\tmei you\t没有\t4\n"
            << "zh\tzhe zhong\t这种\t4\n"
            << "zh\tke\t可\t3\n"
            << "zh\tkei\t尅\t9\n"
            << "zh\tyi\t以\t4\n"
            << "zh\tke yi\t可以\t2\n"
            << "zh\tgong\t共\t3\n"
            << "zh\tzou\t走\t5\n"
            << "zh\tgong zuo\t工作\t2\n"
            << "zh\tmao\t毛\t6000\n"
            << "zh\tai\t爱\t6000\n"
            << "zh\tmao si\t貌似\t10073\n"
            << "zh\tshen\t深\t5\n"
            << "zh\te\t额\t5\n"
            << "zh\tshen e\t深恶\t6\n"
            << "zh\tgang\t港\t4\n"
            << "zh\tkou\t口\t4\n"
            << "zh\tgang kou\t港口\t4\n"
            << "zh\tbei jing\t北京\t2\n"
            << "latin\tvime\tvime\t20\n"
            // OpenCC s2t/t2s/tw/hk
            << "s2t\t国\t國\t0\n"
            << "t2s\t國\t国\t0\n"
            << "t2s\t中國\t中国\t0\n"
            << "s2t\t中国\t中國\t0\n"
            << "tw\t中國\t中國\t0\n"
            << "hk\t點\t點\t0\n"
            << "hk\t解\t解\t0\n"
            << "s2t\t点\t點\t0\n"
            << "t2s\t會\t会\t0\n"
            << "s2t\t会\t會\t0\n"
            << "t2s\t點解\t点解\t0\n"
            << "t2s\t乜\t乜\t0\n"
            << "t2s\t嘢\t嘢\t0\n"
            // Group 8: Bopomofo
            << "bopomofo\tni hao\t你好\t1\tㄋㄧ ㄏㄠ\n"
            << "bopomofo\tzhong guo\t中国\t1\tㄓㄨㄥ ㄍㄨㄛ\n"
            // Group 9: Nine-Key, Shuangpin, Wubi, Jyutping
            << "nineKey\tzhong\t中\t2\t94664\n"
            << "nineKey\tguo\t国\t2\t486\n"
            << "nineKey\txiong\t雄\t3\t94664\n"
            << "nineKey\thun\t浑\t3\t486\n"
            << "nineKey\txiong hun\t雄浑\t4\t94664 486\n"
            << "shuangpin\tbei jing\t北京\t1\tbz j;\n"
            << "spCode\tbei\tbz\t0\tmspy\n"
            << "spCode\tjing\tj;\t0\tmspy\n"
            << "spCode\tbei\tbz\t0\tflypy\n"
            << "spCode\tjing\tjk\t0\tflypy\n"
            << "wubi\tiawn\t港\t1\n"
            << "wubi\tiawn\t\xF0\xA2\x9D\xB3\t2000\n" // U+22773 CJK Ext-B
            << "wubi\tlgyi\t国\t1\n"
            << "wubi\tlakg\t國\t2\n"
            << "jyutping\tdim2 gaai2\t點解\t1\tdim gaai\n"
            << "jyutping\tdim2 gaai2 mat1 je5\t點解乜嘢\t2\tdim gaai mat je\n"
            << "jyutping\tdim2 gaai2 wui3 gam2\t點解會噉\t3\tdim gaai wui gam\n"
            // Groups 1, 2, 3: Japanese
            << "ja\tかん\t間\t2000\n"
            << "ja\tあ\tあ\t2000\n"
            << "ja\tれんあい\t恋愛\t1000\n"
            << "ja\tこんあ\tこんあ\t8000\n"
            << "ja\tこんな\tこんな\t1000\n"
            << "ja\tてん\t点\t1000\n"
            << "ja\tてん\t店\t1100\n"
            << "ja\tてん\t転\t1200\n"
            << "ja\tてん\t典\t1300\n"
            << "ja\tてん\t展\t1400\n"
            << "ja\tてん\t添\t1500\n"
            << "ja\tてん\t甜\t1600\n"
            << "ja\tてん\t天\t2500\n" // 8th+ so single-word prefix lookup covers it even past beam
            << "ja\tあん\t安\t2000\n"
            << "ja\tてんあん\t天安\t1500\n"
            << "ja\tはんてん\t飯店\t1000\n"
            << "ja\tとうきょう\t東京\t800\n"
            << "ja\tとうきょ\t当虚\t3000\n"
            << "ja\tにほん\t日本\t800\n"
            << "ja\tにほんご\t日本語\t800\n"
            << "ja\tえ\t得\t900\n"
            << "ja\tえ\t絵\t1500\n"
            << "latin\tut\tut\t500\n";
    }
    const std::string cmd = "\"" + dictc_path + "\" \"" + tsv.string() + "\" \"" + vdict.string() + "\"";
    CHECK(std::system(cmd.c_str()) == 0);
    {
        std::ofstream rad(dir / "vime_radical.dict.yaml");
        rad << "明\triyue\n"
            << "林\tmumu\n";
    }

    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open(vdict.string().c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0,
                    uint64_t token = 0, int status = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, token);
        CHECK(raw);
        std::string json = raw;
        CHECK(json.starts_with("{\"status\":" + std::to_string(status) + ","));
        return json;
    };
    auto contains = [](const std::string &s, std::string_view text) { return s.find(text) != s.npos; };
    auto candidate_index = [](const std::string &json, std::string_view needle) -> int {
        const auto pos = json.find("\"candidates\":[");
        if (pos == json.npos) return -1;
        const auto end = json.find("],\"syllables\"", pos);
        const std::string_view slice = end == json.npos ? std::string_view(json).substr(pos)
                                                        : std::string_view(json).substr(pos, end - pos);
        const std::string pat = "\"text\":\"" + std::string(needle) + "\"";
        const auto hit = slice.find(pat);
        if (hit == slice.npos) return -1;
        int idx = 0;
        for (size_t p = 0; (p = slice.find("\"text\":\"", p)) < hit; p += 8) ++idx;
        return idx;
    };
    auto candidate_count_of = [](const std::string &json, std::string_view needle) -> int {
        const auto pos = json.find("\"candidates\":[");
        if (pos == json.npos) return 0;
        const auto end = json.find("],\"syllables\"", pos);
        const std::string_view slice = end == json.npos ? std::string_view(json).substr(pos)
                                                        : std::string_view(json).substr(pos, end - pos);
        const std::string pat = "\"text\":\"" + std::string(needle) + "\"";
        int count = 0;
        for (size_t p = 0; (p = slice.find(pat, p)) != slice.npos; p += pat.size()) ++count;
        return count;
    };

    // Groups 1 & 3: Japanese nn + vowel splitting, n-alternative ranking, 天安/天 prefix, and raw remainder.
    send("startInput");
    send("setMode", "", 1, 0);
    CHECK(contains(send("type", "kanna"), "\"preedit\":\"かんあ\""));
    send("clearComposition");
    CHECK(contains(send("type", "rennai"), "\"preedit\":\"れんあい\""));
    send("clearComposition");
    auto konna = send("type", "konna");
    CHECK(contains(konna, "\"preedit\":\"こんあ\"") && candidate_index(konna, "こんな") == 0);
    CHECK(contains(send("enter"), "\"insert\":\"こんあ\""));
    auto ten = send("type", "tennanhantenn");
    CHECK(contains(ten, "\"preedit\":\"てんあんはんてん\""));
    const int tianan_idx = candidate_index(ten, "天安");
    CHECK(tianan_idx >= 0);
    auto picked_tianan = send("select", "", tianan_idx);
    CHECK(contains(picked_tianan, "\"insert\":\"天安\"") &&
          contains(picked_tianan, "\"preedit\":\"はんてん\"") &&
          contains(picked_tianan, "\"raw\":\"hantenn\""));
    send("clearComposition");
    send("type", "tennanhantenn");
    auto exp_ten = send("expandedCandidates", "", 256);
    CHECK(candidate_index(exp_ten, "天") >= 0);
    send("clearComposition");
    send("type", "toukyouhantenn");
    send("adjustRange", "", -4);
    auto range_ret = send("enter");
    CHECK(contains(range_ret, "\"insert\":\"東京\"") && contains(range_ret, "\"raw\":\"hantenn\""));
    send("clearComposition");

    // Group 2: Japanese liveConversion, composition vs preedit, toukyout, dismissSuggestions, undoOnBackspace.
    send("privateInput", "", 0);
    send("configure", "", VIME_PREF_LIVE | VIME_PREF_SUGGESTIONS | VIME_PREF_UNDO_CONVERSION);
    auto tkt = send("type", "toukyout");
    CHECK(contains(tkt, "\"preedit\":\"東京t\"") && !contains(tkt, "当虚ut"));
    send("clearComposition");
    auto nhn = send("type", "nihon");
    CHECK(contains(nhn, "\"preedit\":\"日本\"") && contains(nhn, "\"composition\":\"にほn\""));
    send("clearComposition");
    send("type", "toukyou");
    send("space");
    auto typed_e = send("type", "e");
    CHECK(contains(typed_e, "\"composition\":\"え\"") && !contains(typed_e, "\"composition\":\"得\""));
    send("clearComposition");
    send("type", "nihongo");
    CHECK(contains(send("enter"), "\"reconvert\":\"にほんご\""));
    send("setLeftContext", "日本語");
    CHECK(contains(send("dismissSuggestions"), "\"composing\":false") &&
          !contains(send("state"), "\"reconvert\""));
    send("type", "nihon");
    send("select", "", 0);
    send("setLeftContext", "日本");
    auto undo_bs = send("backspace");
    CHECK(contains(undo_bs, "\"delete\":2") && contains(undo_bs, "\"composition\":\"にほn\""));
    auto edit_bs = send("backspace");
    CHECK(contains(edit_bs, "\"composing\":true") && contains(edit_bs, "\"composition\":\"にほ\""));
    send("clearComposition");

    // Group 4: Chinese partial selection does not swallow trailing letter.
    send("setMode", "", 0, 0);
    send("configure", "", VIME_PREF_SUGGESTIONS);
    auto nhm = send("type", "nihaoma");
    const int nihao_idx = candidate_index(nhm, "你好");
    CHECK(nihao_idx >= 0);
    auto nh_picked = send("select", "", nihao_idx);
    CHECK(contains(nh_picked, "\"candidates\":[{\"text\":\"吗\""));
    send("clearComposition");
    auto wzz = send("type", "wozhengzaiceshi");
    const int wzz_idx = candidate_index(wzz, "我正在");
    CHECK(wzz_idx >= 0);
    send("select", "", wzz_idx);
    send("type", "123");
    CHECK(contains(send("state"), "\"preedit\":\"我正在ceshi123\""));
    send("clearComposition");

    // Group 5: Chinese uppercase & acronym boundaries.
    for (auto [typed, expected] : std::vector<std::pair<const char *, const char *>>{
             {"jintianyongVimedazi", "今天用Vime打字"},
             {"Vimehenhaoyong", "Vime很好用"},
             {"woyongGPTxiezuoye", "我用GPT写作业"}}) {
        auto frame = send("type", typed);
        CHECK(candidate_index(frame, expected) == 0);
        send("clearComposition");
    }

    // Group 6: Spelling correction dedup, rank 1..2, full/open gating, and held-prefix post-selection typo.
    for (auto [typed, expected] : std::vector<std::pair<const char *, const char *>>{
             {"shenem", "什么"}, {"keiy", "可以"}, {"gongzo", "工作"}, {"maoai", "貌似"}}) {
        auto frame = send("type", typed);
        const int idx = candidate_index(frame, expected);
        if (!(idx >= 1 && idx <= 2 && candidate_count_of(frame, expected) == 1)) {
            std::cerr << "Group6 " << typed << " idx=" << idx << " frame=" << frame.substr(0, 600) << '\n';
        }
        CHECK(idx >= 1 && idx <= 2);
        CHECK(candidate_count_of(frame, expected) == 1);
        send("clearComposition");
    }
    for (const char *clean : {"nihaom", "zhongg", "shenme", "nihao", "woxiangshuo"}) {
        auto frame = send("type", clean);
        CHECK(!contains(frame, "\"correction\":true"));
        send("clearComposition");
    }
    auto held_typo_full = send("type", "woxianzaishenem");
    const int wxz_idx = candidate_index(held_typo_full, "我现在");
    CHECK(wxz_idx >= 0);
    auto rest_typo = send("select", "", wxz_idx);
    CHECK(candidate_index(rest_typo, "什么") >= 0);
    send("clearComposition");

    // Group 7: Long Chinese prefix right before embedded English stays reachable in initial strip.
    auto long_mixed = send("type", "woxianzailaishishizhegezuixindevimehaiyoumeiyouzhezhong");
    CHECK(candidate_index(long_mixed, "我现在来试试这个最新的") >= 0);
    send("clearComposition");

    // Group 8: Bopomofo spaces with U+2006 and defaults Simplified when VIME_PREF_TRADITIONAL_LAYOUTS is off.
    send("configure", "", VIME_PREF_SUGGESTIONS);
    send("setMode", "", 0, 3);
    CHECK(contains(send("type", "ㄋㄧˇㄏㄠˇ"), "\"preedit\":\"ㄋㄧˇ\xE2\x80\x86ㄏㄠˇ\""));
    send("backspace");
    send("backspace");
    CHECK(contains(send("state"), "\"preedit\":\"ㄋㄧˇ\xE2\x80\x86ㄏ\""));
    send("clearComposition");
    CHECK(contains(send("type", "ㄓㄨㄥㄍㄨㄛ"), "\"text\":\"中国\""));
    send("clearComposition");

    // Group 9: Jyutping suggestions (Trad + Simp), Nine-Key raw + 4 backspaces, MS Shuangpin ';', Wubi iawn & zguo.
    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_TRADITIONAL | VIME_PREF_TRADITIONAL_LAYOUTS);
    send("setMode", "", 0, 7);
    send("type", "dimgaai");
    CHECK(contains(send("select", "", 0), "\"insert\":\"點解\""));
    auto jp_trad = send("state");
    CHECK(contains(jp_trad, "\"text\":\"乜嘢\"") && contains(jp_trad, "\"text\":\"會噉\"") &&
          !contains(jp_trad, "\"text\":\"会噉\""));
    send("configure", "", VIME_PREF_SUGGESTIONS);
    send("setMode", "", 0, 7);
    send("type", "dimgaai");
    CHECK(contains(send("select", "", 0), "\"insert\":\"点解\""));
    auto jp_simp = send("state");
    CHECK(contains(jp_simp, "\"text\":\"乜嘢\"") && contains(jp_simp, "\"text\":\"会噉\"") &&
          !contains(jp_simp, "\"text\":\"會噉\""));

    send("setMode", "", 0, 1);
    send("type", "94664486");
    auto xiong = send("chooseSyllable", "xiong");
    CHECK(contains(xiong, "\"raw\":\"xiong'486\""));
    send("backspace", "", 0, 1);
    send("backspace", "", 0, 1);
    CHECK(contains(send("backspace", "", 0, 1), "\"raw\":\"xiong'\""));
    CHECK(contains(send("backspace", "", 0, 1), "\"raw\":\"94664\""));
    send("clearComposition");

    send("setMode", "", 0, 2);
    send("shuangpinScheme", "mspy");
    auto idle_semi = send("type", ";");
    CHECK(contains(idle_semi, "\"insert\":\";\"") && contains(idle_semi, "\"composing\":false"));
    auto mspy_comp = send("type", "bzj;");
    CHECK(contains(mspy_comp, "\"composing\":true") && contains(mspy_comp, "\"text\":\"北京\""));
    send("clearComposition");

    send("setMode", "", 0, 6);
    send("configure", "", VIME_PREF_SUGGESTIONS);
    auto iawn_commit = send("type", "iawn");
    CHECK(contains(iawn_commit, "\"insert\":\"港\"") && contains(iawn_commit, "\"composing\":false"));
    CHECK(contains(send("state"), "\"text\":\"口\""));

    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_TRADITIONAL | VIME_PREF_TRADITIONAL_LAYOUTS);
    auto zguo = send("type", "zguo");
    CHECK(contains(zguo, "\"text\":\"國\"") && contains(zguo, "\"note\":\"lgyi\""));
    send("clearComposition");

    (void)demo_dict_path;
    fs::remove_all(dir);
}

static void test_cross_layer_seams(const std::string &dictc_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_seams_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    const fs::path tsv = dir / "seam.tsv";
    const fs::path vdict = dir / "seam.vdict";
    const fs::path store_path = dir / "personal.vusr";
    {
        std::ofstream out(tsv);
        out << "# language\treading\ttext\tcost\n"
            << "zh\tni\t你\t2\n"
            << "zh\thao\t好\t3\n"
            << "zh\tni hao\t你好\t1\n"
            << "zh\thao ma\t好吗\t2\n"
            << "zh\tni hao ma\t你好吗\t3\n"
            << "zh\tshi jie\t世界\t2\n"
            << "zh\tce\t测\t3\n"
            << "zh\tshi\t试\t3\n"
            << "zh\tce shi\t测试\t2\n"
            << "zh\tping\t平\t1\n"
            << "zh\tping\t乒\t5\n"
            << "zh\tan\t安\t2\n"
            << "zh\tping an\t平安\t1\n"
            << "zh\tzhong\t中\t1\n"
            << "zh\tguo\t国\t2\n"
            << "zh\tzhong guo\t中国\t1\n"
            << "s2t\t测试\t測試\t0\n"
            << "t2s\t測試\t测试\t0\n"
            << "wubi\tkhk\t中\t1\n"
            << "wubi\tlgyi\t国\t1\n"
            << "ja\tにほん\t日本\t1\n"
            << "ja\tほん\t本\t2\n"
            << "ja\tがっこう\t学校\t1\n"
            << "jaNext\tほん\tｶﾅ\t1\n"
            << "jaNext\tほん\tを\t2\n"
            << "jpinyin\tじかん\t時間\t1000\tshijian\n"
            << "korean\t한글\t한글\t100\tㅎㅏㄴㄱㅡㄹ\n"
            << "korean\t세계\t세계\t100\tㅅㅔㄱㅖ\n";
    }
    const std::string cmd = "\"" + dictc_path + "\" \"" + tsv.string() + "\" \"" + vdict.string() + "\"";
    CHECK(std::system(cmd.c_str()) == 0);
    {
        std::ofstream rad(dir / "vime_radical.dict.yaml");
        rad << "明\triyue\n"
            << "林\tmumu\n";
    }

    auto write_bin = [&](const char *name, const std::vector<std::string> &blocked) {
        auto bytes = vime::ExclusionList::encode_table(blocked, {});
        std::ofstream out(dir / name, std::ios::binary);
        out.write(reinterpret_cast<const char *>(bytes.data()), std::streamsize(bytes.size()));
    };
    write_bin("PredictionBlocklist.bin", {"好吗", "你好吗"});
    write_bin("PredictionBlocklistJapanese.bin", {"カナ"});
    write_bin("PredictionBlocklistKorean.bin", {"세계"});
    write_bin("LearningExclusions.bin", {"测试", "乒"});
    {
        std::ofstream out(dir / "PinyinFalseFriends.tsv");
        out << "時間\t时间\tとき\tとき\n";
    }

    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open_with_store(vdict.string().c_str(), dir.c_str(), store_path.c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0,
                    uint64_t token = 0, int expect_status = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, token);
        CHECK(raw);
        std::string json = raw;
        for (size_t at; (at = json.find("\xE2\x80\x86")) != json.npos;) json.erase(at, 3);
        if (!json.starts_with("{\"status\":" + std::to_string(expect_status) + ","))
            std::cerr << action << " " << arg << " " << value << " -> " << json.substr(0, 300) << '\n';
        CHECK(json.starts_with("{\"status\":" + std::to_string(expect_status) + ","));
        return json;
    };
    auto contains = [](const std::string &s, std::string_view text) { return s.find(text) != s.npos; };

    send("startInput");
    send("privateInput", "", 0);

    // 1. PredictionBlocklist applies when VIME_PREF_REGION_CN is OFF; LearningExclusions does not.
    send("configure", "", VIME_PREF_SUGGESTIONS);
    send("setMode", "", 0, 0);
    auto ping_open = send("type", "ping");
    CHECK(contains(ping_open, "\"candidates\":[{\"text\":\"平\"") && contains(ping_open, "\"text\":\"乒\""));
    auto learn_ping = send("select", "", 1);
    const auto lrev_pos = learn_ping.find("\"learningRevision\":");
    CHECK(lrev_pos != learn_ping.npos);
    const uint64_t ping_lrev = std::stoull(learn_ping.substr(lrev_pos + 19));
    send("setLeftContext", "乒");
    send("acknowledge", "1", 0, 0, ping_lrev);
    CHECK(contains(send("type", "ping"), "\"candidates\":[{\"text\":\"乒\""));
    send("clearComposition");

    send("type", "ni");
    auto after_ni = send("select", "", 0);
    send("setLeftContext", "你");
    CHECK(contains(send("setSuggestions", "好吗\n世界", 0, 0, revision(after_ni)), "\"text\":\"世界\"") &&
          !contains(send("state"), "\"text\":\"好吗\""));

    send("setMode", "", 1, 0);
    send("type", "hon");
    auto after_hon = send("select", "", 0);
    CHECK(!contains(after_hon, "\"text\":\"ｶﾅ\"") && contains(after_hon, "\"text\":\"を\""));

    send("setMode", "", 2, 0);
    send("type", "ㅅㅔㄱㅖ");
    auto ko_blocked = send("space");
    CHECK(contains(ko_blocked, "\"insert\":\"세계 \"") && !contains(ko_blocked, "\"learningRevision\""));

    // 2. Flip VIME_PREF_REGION_CN ON: learned excluded words lose personal promotion via PersonalFilter
    // while static base conversion remains; t2s blocks Traditional excluded anchors and blocks setSuggestions.
    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_REGION_CN);
    send("setMode", "", 0, 0);
    auto ping_filtered = send("type", "ping");
    CHECK(contains(ping_filtered, "\"candidates\":[{\"text\":\"平\"") &&
          contains(ping_filtered, "\"text\":\"乒\""));
    send("clearComposition");

    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_REGION_CN | VIME_PREF_TRADITIONAL);
    send("type", "ceshi");
    auto trad_excl = send("select", "", 0);
    CHECK(contains(trad_excl, "\"insert\":\"測試\"") && contains(trad_excl, "\"candidates\":[]") &&
          !contains(trad_excl, "\"learningRevision\""));
    const uint64_t blocked_rev = revision(trad_excl);
    CHECK(blocked_rev == 0);
    auto blocked_sug = send("setSuggestions", "世界", 0, 0, 1);
    CHECK(!contains(blocked_sug, "\"text\":\"世界\"") && contains(blocked_sug, "\"candidates\":[]"));
    auto blocked_zero = send("setSuggestions", "世界", 0, 0, 0);
    CHECK(!contains(blocked_zero, "\"text\":\"世界\"") && contains(blocked_zero, "\"candidates\":[]"));

    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_REGION_CN);
    // "測試" still sits in chinese_tail, so tail_ctx "測試你好" must stay blocked (t2s).
    send("type", "nihao");
    auto tail_blocked = send("select", "", 0);
    CHECK(revision(tail_blocked) == 0 && contains(tail_blocked, "\"candidates\":[]"));

    send("setLeftContext", "今天");
    send("type", "nihao");
    auto good_commit = send("select", "", 0);
    const uint64_t good_rev = revision(good_commit);
    CHECK(good_rev > 0);
    send("setSuggestions", "世界", 0, 0, 0, VIME_STALE);
    auto sug_filtered = send("setSuggestions", "测试\n世界", 0, 0, good_rev);
    CHECK(!contains(sug_filtered, "\"text\":\"测试\"") && contains(sug_filtered, "\"text\":\"世界\""));

    auto imp = send("importEvents",
                    "VIME-EVENTS\t1\n"
                    "2\t1\t2048\t1\tceshi\tce shi\t測試\n"
                    "3\t1\t2048\t1\tceshi\tce shi\t测试\n"
                    "4\t21\t2048\t1\tㅅㅔㄱㅖ\tㅅㅔㄱㅖ\t세계\n"
                    "5\t1\t2048\t1\tnihao\tni hao\t你好\n");
    CHECK(contains(imp, "\"imported\":1") && contains(imp, "\"skipped\":3"));

    // 3. Private mode blocks learning, suggestions, setSuggestions, selectionFallback/Reading, and restore.
    send("startInput");
    send("privateInput", "", 1);
    send("configure", "", VIME_PREF_SUGGESTIONS);
    send("setMode", "", 0, 0);
    send("type", "nihao");
    auto priv_sel = send("select", "", 0);
    CHECK(!contains(priv_sel, "\"learningRevision\"") && contains(priv_sel, "\"candidates\":[]"));
    send("setSuggestions", "世界", 0, 0, revision(priv_sel), VIME_UNSUPPORTED);
    send("selectionFallback", "你好\tni hao", 0, 0, 0, VIME_UNSUPPORTED);
    send("selectionReading", "你好", 1, 0, 0, VIME_UNSUPPORTED);
    send("acknowledge", "1", 0, 0, revision(priv_sel), VIME_UNSUPPORTED);

    // 4. Korean empty-reading forget & Cheonjiin -> 2-beolsik transition.
    send("startInput");
    send("privateInput", "", 0);
    send("clearLearning", "forget\tko\t\t한글");
    send("setMode", "", 2, 1);
    send("cheonjiin", "ㄱ");
    auto cji_to_ko = send("type", "ㅇ");
    CHECK(contains(cji_to_ko, "\"insert\":\"ㄱ\"") && contains(cji_to_ko, "\"preedit\":\"ㅇ\""));
    CHECK(contains(send("type", "ㅏ"), "\"preedit\":\"아\""));
    CHECK(contains(send("type", "ㄴ"), "\"preedit\":\"안\""));
    send("clearComposition");

    // 5. Seam 5 presentations: Japanese false friend + typo metadata + Wubi z lookup & chooseCharacter + template.
    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_PINYIN_KANJI);
    send("setMode", "", 1, 0);
    auto ff = send("type", "shijian");
    CHECK(contains(ff, "\"text\":\"時間\"") && contains(ff, "日语义：时间") &&
          !contains(ff, "\"ruby\":\"じかん\"") && contains(ff, "\"note\":\"とき · 日语说法\""));
    send("clearComposition");
    auto ja_typo = send("type", "gakkpu");
    CHECK(contains(ja_typo, "\"text\":\"学校\"") && contains(ja_typo, "\"correction\":true") &&
          contains(ja_typo, "\"originalReading\":\"がっkぷ\"") &&
          contains(ja_typo, "\"suggestedReading\":\"がっこう\""));
    send("clearComposition");

    send("setMode", "", 0, 6);
    auto zg = send("type", "zguo");
    CHECK(contains(zg, "\"text\":\"国\"") && contains(zg, "\"note\":\"lgyi\""));
    send("clearComposition");
    auto zzg = send("type", "zzhongguo");
    CHECK(contains(zzg, "\"text\":\"中国\""));
    CHECK(contains(send("candidateActions", "", 0, 0, revision(zzg)), "\"characters\":[\"中\",\"国\"]"));
    CHECK(contains(send("chooseCharacter", "1", 0, 0, revision(zzg)), "\"insert\":\"国\""));

    send("setMode", "", 0, 0);
    send("setDate", "", 20261213);
    send("syncUserDictionary", "nihao\t你好{date:yyyy}\n", 0);
    CHECK(contains(send("type", "nihao"), "\"text\":\"你好2026\""));
    send("clearComposition");

    host.reset();
    fs::remove_all(dir);
}

static void test_wave1_p0(const std::string &dictc_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_wave1_p0_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    struct Cleanup {
        fs::path path;
        ~Cleanup() { std::error_code ec; fs::remove_all(path, ec); }
    } cleanup{dir};

    const fs::path tsv = dir / "wave1.tsv";
    const fs::path vdict = dir / "wave1.vdict";
    {
        std::ofstream out(tsv);
        out << "s2t\t余\t餘\t0\n"
            << "s2t\t广东\t廣東\t0\n"
            << "t2s\t廣東\t广东\t0\n"
            << "t2s\t話\t话\t0\n"
            << "hk\t裏\t裡\t0\n"
            << "zh\tguang dong\t廣東\t1\n"
            << "jyutping\tjyu4\t余\t1\tjyu\n"
            << "jyutping\tleoi5\t裏\t1\tleoi\n"
            << "jyutping\tgwong2 dung1\t廣東\t1\tgwong dung\n"
            << "jyutping\tgwong2 dung1 waa2\t廣東話\t1\tgwong dung waa\n"
            << "initials\tni hao\t你好\t1\tn h\n"
            << "nineKey\tni\t你\t2\t64\n"
            << "nineKey\tmi\t米\t3\t64\n"
            << "nineKey\thao\t好\t3\t426\n"
            << "nineKey\tshi\t是\t1\t744\n"
            << "nineKey\tni hao\t你好\t1\t64 426\n"
            << "nineKey\tni hao shi\t你好是\t1\t64 426 744\n"
            << "ja\tあ\t亜\t1\n"
            << "ja\tい\t以\t1\n";
    }
    const std::string cmd = "\"" + dictc_path + "\" \"" + tsv.string() + "\" \"" + vdict.string() + "\"";
    CHECK(std::system(cmd.c_str()) == 0);
    {
        std::ofstream rad(dir / "vime_radical.dict.yaml");
        rad << "明\triyue\n"
            << "林\tmumu\n";
    }

    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open(vdict.string().c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, 0);
        CHECK(raw);
        std::string json(raw);
        for (size_t at; (at = json.find("\xE2\x80\x86")) != json.npos;) json.erase(at, 3);
        if (!json.starts_with("{\"status\":0,"))
            std::cerr << action << " " << arg << " -> " << json.substr(0, 300) << '\n';
        CHECK(json.starts_with("{\"status\":0,"));
        return json;
    };
    auto contains = [](const std::string &s, std::string_view text) { return s.find(text) != s.npos; };

    send("startInput");
    send("privateInput", "", 0);
    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_TRADITIONAL | VIME_PREF_TRADITIONAL_LAYOUTS);

    // DIFF-057: Cantonese VIME_HONG_KONG applies t2hk without running s2t over Traditional entries,
    // while Simplified anchors convert Simplified -> Traditional before looking up Jyutping continuations.
    send("setMode", "", 0, 7);
    auto jyu = send("type", "jyu4");
    CHECK(contains(jyu, "\"text\":\"余\"") && !contains(jyu, "\"text\":\"餘\""));
    send("clearComposition");
    auto leoi = send("type", "leoi5");
    CHECK(contains(leoi, "\"text\":\"裡\""));
    send("clearComposition");
    send("configure", "", VIME_PREF_SUGGESTIONS);
    send("type", "gwong2dung1");
    auto jp_sug = send("select");
    CHECK(contains(jp_sug, "\"insert\":\"广东\"") && contains(jp_sug, "\"text\":\"话\""));

    // DIFF-042: 12-key Kana selection, modifier/undo no-op while highlighted, and flick symbol inside composition.
    send("setMode", "", 1, 0);
    send("kana", "", 0, 0); // あ
    auto hl = send("space");
    CHECK(contains(hl, "\"selected\":true") && contains(hl, "\"text\":\"亜\""));
    auto mod_hl = send("kanaModifier");
    CHECK(contains(mod_hl, "\"selected\":true") && contains(mod_hl, "\"text\":\"亜\""));
    auto undo_hl = send("kanaUndo");
    CHECK(contains(undo_hl, "\"selected\":true") && contains(undo_hl, "\"text\":\"亜\""));
    auto next_k = send("kana", "", 0, 0);
    CHECK(contains(next_k, "\"insert\":\"亜\"") && contains(next_k, "\"preedit\":\"あ\""));
    auto sym_open = send("kana", "", 7, 1); // 「 flick inside composition
    CHECK(contains(sym_open, "\"composing\":true") && contains(sym_open, "\"preedit\":\"あ「\""));
    send("kana", "", 0, 1); // い
    CHECK(contains(send("state"), "\"text\":\"亜「以\""));
    send("clearComposition");

    // DIFF-021: Nine-Key host syllable rail strips multiple/1-letter locked prefixes cleanly.
    send("setMode", "", 0, 1);
    send("type", "64");
    auto lock_init = send("chooseSyllable", "n");
    CHECK(contains(lock_init, "\"lockedSyllables\":\"n\"") && contains(lock_init, "\"text\":\"你好\""));
    send("clearComposition");
    send("type", "64426744");
    auto lock_ni = send("chooseSyllable", "ni");
    CHECK(contains(lock_ni, "\"lockedSyllables\":\"ni\"") && contains(lock_ni, "\"syllable\":\"hao\""));
    auto lock_hao = send("chooseSyllable", "hao");
    CHECK(contains(lock_hao, "\"lockedSyllables\":\"ni hao\"") && contains(lock_hao, "\"syllable\":\"shi\""));
}

static void test_wave2_a(const std::string &dictc_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_wave2a_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    struct Cleanup {
        fs::path path;
        ~Cleanup() { std::error_code ec; fs::remove_all(path, ec); }
    } cleanup{dir};

    const fs::path tsv = dir / "wave2a.tsv";
    const fs::path vdict = dir / "wave2a.vdict";
    {
        std::ofstream out(tsv);
        out << "ja\tぱん\tパン\t1\n"
            << "ja\tこん\t今\t1\n"
            << "ja\tきょう\t今日\t1\n"
            << "ja\tきょ\t虚\t1\n"
            << "ja\tう\t右\t1\n"
            << "ja\tにほんご\tン゙\t1\n"
            << "ja\tさんかげつ\t3ヶ月\t2\n"
            << "ja\tいちまん\t1万\t2\n"
            << "ja\tひゃくぱーせんと\t一00%\t2\n"
            << "ja\tええ\tAぇ!\t2\n"
            << "ja\tちゅうごくけいざい\t中国経済\t2\n"
            << "ja\tけいざいもんだい\t仮名語\t9000\n"
            << "jpinyin\tけいざい\t経済\t1000\tjingji\n"
            << "jpinyin\tもんだい\t問題\t1000\twenti\n"
            << "jpinyin\tちゅうごく\t中国\t1000\tzhongguo\n"
            << "emoji\tぱん\t🍞\t1\n"
            << "emoji\tきょう\t📅\t1\n";
    }
    const std::string cmd = "\"" + dictc_path + "\" \"" + tsv.string() + "\" \"" + vdict.string() + "\"";
    CHECK(std::system(cmd.c_str()) == 0);
    {
        std::ofstream rad(dir / "vime_radical.dict.yaml");
        rad << "明\triyue\n"
            << "林\tmumu\n";
    }

    // DIFF-047 special.hpp unit checks: "いま" unpadded hour, Era <-> Seireki, M/D weekday.
    {
        vime::special::Options ima_opt;
        const std::time_t now_utc = std::time(nullptr);
        const int cur_sod = int((now_utc % 86400 + 86400) % 86400);
        ima_opt.has_offset = true;
        ima_opt.offset_seconds = (9 * 3600 + 5 * 60) - cur_sod;
        auto ima = vime::special::japanese_candidates("いま", ima_opt);
        CHECK(!ima.empty() && ima[0] == "9:05");
        ima_opt.fixed_date = 20240501;
        auto rel = vime::special::japanese_candidates("きょう", ima_opt);
        CHECK(std::find(rel.begin(), rel.end(), "令和6年5月1日") != rel.end());
        ima_opt.fixed_date = 19950101;
        rel = vime::special::japanese_candidates("きょう", ima_opt);
        CHECK(std::find(rel.begin(), rel.end(), "平成7年1月1日") != rel.end());
        auto yr = vime::special::japanese_candidates("2024ねん", ima_opt);
        CHECK(std::find(yr.begin(), yr.end(), "令和6年") != yr.end());
        auto rev_yr = vime::special::japanese_candidates("れいわ6ねん", ima_opt);
        CHECK(std::find(rev_yr.begin(), rev_yr.end(), "2024年") != rev_yr.end());
        ima_opt.fixed_date = 20260314;
        auto md = vime::special::japanese_candidates("3/14", ima_opt, "3/14");
        CHECK(std::find(md.begin(), md.end(), "3月14日(土)") != md.end());
    }

    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open(vdict.string().c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, 0);
        CHECK(raw);
        std::string json(raw);
        for (size_t at; (at = json.find("\xE2\x80\x86")) != json.npos;) json.erase(at, 3);
        if (!json.starts_with("{\"status\":0,"))
            std::cerr << action << " " << arg << " -> " << json.substr(0, 300) << '\n';
        CHECK(json.starts_with("{\"status\":0,"));
        return json;
    };
    auto contains = [](const std::string &s, std::string_view text) { return s.find(text) != s.npos; };

    send("startInput");
    send("systemLexicon", "j\tコン\tこんにちは\n");
    send("setDate", "", 20261214);
    send("setMode", "", 1, 0);

    // DIFF-044: VIME_PREF_NO_JA_NUMBERS suppresses convertsNumbers and kanji numeral forms.
    send("configure", "", VIME_PREF_NO_JA_NUMBERS | VIME_PREF_SUGGESTIONS);
    auto num_off = send("type", "123");
    CHECK(!contains(num_off, "\"convertsNumbers\":true") && !contains(num_off, "\"text\":\"百二十三\""));
    send("clearComposition");

    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_PINYIN_KANJI);
    // DIFF-047: 123 preserves number forms ahead of 1:23; 1000000 -> 1,000,000; u+3042 -> あ; foo@ -> foo@gmail.com.
    auto t123 = send("type", "123");
    CHECK(contains(t123, "\"text\":\"1:23\""));
    CHECK(t123.find("\"text\":\"百二十三\"") < t123.find("\"text\":\"1:23\""));
    send("clearComposition");
    CHECK(contains(send("type", "1000000"), "\"text\":\"1,000,000\""));
    send("clearComposition");
    CHECK(contains(send("type", "u+3042"), "\"text\":\"あ\""));
    send("clearComposition");
    CHECK(contains(send("type", "foo@"), "\"text\":\"foo@gmail.com\""));
    send("clearComposition");

    // DIFF-046: Japanese inline emoji & system shortcut trigger on pending 'n' and narrowed range.
    auto pan = send("type", "pan");
    CHECK(contains(pan, "\"text\":\"🍞\""));
    send("clearComposition");
    auto kon = send("type", "kon");
    CHECK(contains(kon, "\"text\":\"こんにちは\""));
    send("clearComposition");
    send("type", "kyouu");
    send("setRange", "", 4);
    CHECK(contains(send("state"), "\"text\":\"📅\""));
    send("clearComposition");

    // Stage E keeps multi-word jpinyin compounds ("経済問題", "中国経済"); unfinished tail "jingjiwen"
    // leads with "経済" prefix & shows "経済wen", and live VIME_PREF_PINYIN_KANJI toggle freezes when highlighted.
    auto jjwt = send("type", "jingjiwenti");
    CHECK(contains(jjwt, "\"text\":\"経済問題\""));
    send("clearComposition");
    auto jj = send("type", "jingjiwen");
    CHECK(contains(jj, "\"text\":\"経済\""));
    auto jj_sp = send("space");
    CHECK(contains(jj_sp, "\"preedit\":\"経済wen\""));
    send("configure", "", VIME_PREF_SUGGESTIONS);
    CHECK(contains(send("state"), "\"selected\":true") && contains(send("state"), "\"text\":\"経済\""));
    send("clearComposition");
    send("configure", "", VIME_PREF_SUGGESTIONS);
    send("type", "jingjiwen");
    CHECK(!contains(send("state"), "\"text\":\"経済\""));
    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_PINYIN_KANJI);
    CHECK(contains(send("state"), "\"text\":\"経済\""));
    send("clearComposition");
    auto zgj = send("type", "zhongguojingji");
    CHECK(contains(zgj, "\"text\":\"中国経済\""));
    send("clearComposition");

    // DIFF-049: Width annotations ("半角片假名", "全角英数字") & Katakana "range".
    auto k5 = send("type", "5kiro");
    CHECK(contains(k5, "\"text\":\"5ｷﾛ\"") && contains(k5, "\"note\":\"半角片假名\""));
    send("clearComposition");
    auto fw = send("type", "12345");
    CHECK(contains(fw, "\"text\":\"１２３４５\"") && contains(fw, "\"note\":\"全角英数字\""));
    send("clearComposition");
    send("togglePrimaryVariant"); // ア
    send("type", "kyouu");
    send("setRange", "", 4);
    CHECK(contains(send("state"), "\"range\":\"キョウ｜ウ\""));
    send("clearComposition");
    send("togglePrimaryVariant"); // あ

    // DIFF-059: Malformed surface filter drops "ン゙" and "一00%" while preserving "3ヶ月", "1万", "Aぇ!".
    CHECK(!contains(send("type", "nihongo"), "\"text\":\"ン゙\""));
    send("clearComposition");
    CHECK(!contains(send("type", "hyakupa-sento"), "\"text\":\"一00%\""));
    send("clearComposition");
    CHECK(contains(send("type", "sankagetsu"), "\"text\":\"3ヶ月\""));
    send("clearComposition");
    CHECK(contains(send("type", "ichiman"), "\"text\":\"1万\""));
    send("clearComposition");
    CHECK(contains(send("type", "ee"), "\"text\":\"Aぇ!\""));
    send("clearComposition");
}

static void test_wave2_b(const std::string &dictc_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_wave2b_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    struct Cleanup {
        fs::path path;
        ~Cleanup() { std::error_code ec; fs::remove_all(path, ec); }
    } cleanup{dir};

    const fs::path tsv = dir / "wave2b.tsv";
    const fs::path vdict = dir / "wave2b.vdict";
    const fs::path store_path = dir / "personal.vusr";
    {
        std::ofstream out(tsv);
        out << "zh\tni\t你\t1\n"
            << "zh\tba\t八\t1\n"
            << "zh\ter\t二\t1\n"
            << "zh\tlun\t论\t1\n"
            << "zh\tnve\t虐\t1\n"
            << "zh\tju xing\t举行\t1\n"
            << "zh\tni hao\t你好\t1\n"
            << "zh\tzao an\t早安\t10\n"
            << "bopomofo\tba\t八\t1\tㄅㄚ\n"
            << "bopomofo\tni\t你\t1\tㄋㄧ\n"
            << "bopomofo\tni hao\t你好\t1\tㄋㄧ ㄏㄠ\n"
            << "initials\tni hao\t你好\t1\tn h\n"
            << "initials\tzhong guo\t中国\t1\tz g\n"
            << "initials\tju xing\t举行\t1\tj x\n"
            << "spCode\tni\tni\t0\tflypy\n"
            << "spCode\thao\thc\t0\tflypy\n"
            << "spCode\tshi\tui\t0\tflypy\n"
            << "spCode\tni\tni\t0\tmspy\n"
            << "spCode\ter\tor\t0\tmspy\n"
            << "ja\tかし\t貸し\t1\n"
            << "korean\t한\t한\t10\tㅎㅏㄴ\n"
            << "korean\t한글\t한글\t1\tㅎㅏㄴㄱㅡㄹ\n"
            << "latin\tiphone\tiPhone\t10\n"
            << "latin\twave\twave\t10\n"
            << "emoji\twave\t👋\t1\n"
            << "emoji\t你\t👋\t1\n"
            << "emoji\tne\t🅰️\t1\n"
            << "emoji\tね\t🅱️\t1\n";
    }
    const std::string cmd = "\"" + dictc_path + "\" \"" + tsv.string() + "\" \"" + vdict.string() + "\"";
    CHECK(std::system(cmd.c_str()) == 0);
    {
        vime_store *raw = nullptr;
        CHECK(vime_store_open(store_path.c_str(), &raw) == VIME_OK);
        vime_user_event ev[] = {
            {1, VIME_ZH, VIME_REGISTERED, "zaoan", "zao an", "早安{date:yyyy}", 1}
        };
        uint32_t applied = 0;
        CHECK(vime_store_apply(raw, ev, 1, &applied) == VIME_OK && applied == 1);
        vime_store_close(raw);
    }

    // B-11: shuangpin_hints includes "er" on mspy ("or").
    {
        vime_dictionary *raw_dict = nullptr;
        CHECK(vime_dictionary_map(vdict.string().c_str(), &raw_dict) == VIME_OK);
        auto hints = vime::shuangpin_hints(raw_dict, "mspy");
        bool has_er = false;
        for (const auto &[k, label] : hints)
            if (k == 'r' && label.find("er") != std::string::npos) has_er = true;
        CHECK(has_er);
        vime_dictionary_close(raw_dict);
    }

    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open_with_store(vdict.string().c_str(), nullptr, store_path.c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, 0);
        CHECK(raw);
        std::string json(raw);
        for (size_t at; (at = json.find("\xE2\x80\x86")) != json.npos;) json.erase(at, 3);
        if (!json.starts_with("{\"status\":0,"))
            std::cerr << action << " " << arg << " -> " << json.substr(0, 300) << '\n';
        CHECK(json.starts_with("{\"status\":0,"));
        return json;
    };
    auto contains = [](const std::string &s, std::string_view text) { return s.find(text) != s.npos; };

    // B-05: releaseInactiveResources clears in_field so management() unblocks after private startInput.
    send("startInput");
    bool mgmt_blocked = false;
    try { (void)vime::management(host.get()); }
    catch (vime_status st) { mgmt_blocked = (st == VIME_UNSUPPORTED); }
    CHECK(mgmt_blocked);
    send("releaseInactiveResources");
    CHECK(vime::management(host.get()).path == store_path.string());

    send("startInput");
    send("privateInput", "", 0);
    send("setDate", "", 20261215);
    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_TRADITIONAL_LAYOUTS);

    // B-09 & B-10: emojiTones applies to both emojiSearch and englishWord; Hiragana precedes ASCII in emojiSearch.
    send("emojiTones", "👋\t👋🏽\n");
    auto es_wave = send("emojiSearch", "wave");
    CHECK(contains(es_wave, "\"results\":[\"👋🏽\"]"));
    auto es_ne = send("emojiSearch", "ne");
    CHECK(es_ne.find("🅱️") < es_ne.find("🅰️"));
    auto ew_wave = send("englishWord", "wave");
    CHECK(contains(ew_wave, "\"emoji\":[\"👋🏽\"]"));

    // DIFF-052 & B-12: inline emoji emits "emoji":true, v123.45 emits "special":true,
    // and held registered phrase template expands across partial selection + suffix selection.
    send("setMode", "", 0, 0);
    auto em_ni = send("type", "ni");
    CHECK(contains(em_ni, "\"text\":\"👋🏽\"") && contains(em_ni, "\"emoji\":true"));
    send("clearComposition");
    auto v_amt = send("type", "v123.45");
    CHECK(contains(v_amt, "\"text\":\"壹佰贰拾叁元肆角伍分\"") && contains(v_amt, "\"special\":true"));
    send("clearComposition");
    send("type", "zaoanni");
    send("setRange", "", 5);
    auto part_tpl = send("select", "", 0);
    CHECK(contains(part_tpl, "\"preedit\":\"早安2026ni\""));
    auto done_tpl = send("select", "", 0);
    CHECK(contains(done_tpl, "\"insert\":\"早安2026你\""));

    // DIFF-062 & B-07: luen/nue/jvx, Bopomofo 1-symbol & separator, and toned selectionFallback.
    CHECK(contains(send("type", "luen"), "\"text\":\"论\""));
    send("clearComposition");
    CHECK(contains(send("type", "nue"), "\"text\":\"虐\""));
    send("clearComposition");
    CHECK(contains(send("type", "jvx"), "\"text\":\"举行\""));
    send("clearComposition");
    send("selectionFallback", "陌词\tnǐ hǎo");
    auto sr = send("selectionReading", "陌词", 1);
    CHECK(contains(sr, "\"reading\":\"ni hao\"") && contains(sr, "\"text\":\"你好\""));
    send("clearComposition");
    send("setMode", "", 0, 3);
    CHECK(contains(send("type", "ㄅ"), "\"text\":\"八\""));
    send("clearComposition");
    CHECK(contains(send("type", "ㄋ'ㄏㄠ"), "\"text\":\"你好\""));
    send("clearComposition");

    // DIFF-050: Flypy 1st-key display "sh" and scheme-aware "vg" -> "中国".
    send("setMode", "", 0, 2);
    send("shuangpinScheme", "flypy");
    CHECK(contains(send("type", "u"), "\"preedit\":\"sh\""));
    send("clearComposition");
    CHECK(contains(send("type", "vg"), "\"text\":\"中国\""));
    send("clearComposition");

    // DIFF-043: Korean raw jamo strokes and multi-char Japanese deleteStep.
    send("setMode", "", 2, 0);
    CHECK(contains(send("type", "ㅎㅏㄴ"), "\"raw\":\"ㅎㅏㄴ\""));
    send("clearComposition");
    send("setMode", "", 1, 0);
    send("type", "kashi");
    send("deleteStepsBegin");
    CHECK(contains(send("deleteStep", "", -1), "\"deleteTaken\":\"shi\""));
    send("clearComposition");

    // DIFF-054: English mixed-case "iph" -> "iPhone".
    send("setMode", "", 0, 0);
    send("toggleEnglish");
    send("type", "iph");
    CHECK(contains(send("state"), "\"text\":\"iPhone\""));
    send("toggleEnglish");
}

static void test_wave2_c(const std::string &dictc_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_wave2c_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    struct Cleanup {
        fs::path path;
        ~Cleanup() { std::error_code ec; fs::remove_all(path, ec); }
    } cleanup{dir};

    const fs::path tsv = dir / "wave2c.tsv";
    const fs::path vdict = dir / "wave2c.vdict";
    {
        std::ofstream out(tsv);
        out << "zh\tshou ji ke\t手机壳\t8000\n"
            << "initials\tshou ji ke\t手机壳\t8000\ts j k\n"
            << "zh\tshou ji\t手机\t1\n"
            << "zh\thuan ge di fang\t换个地方\t100\n"
            << "initials\thuan ge di fang\t换个地方\t100\th g d f\n"
            << "zh\tzhu yi an quan\t注意安全\t100\n"
            << "initials\tzhu yi an quan\t注意安全\t100\tz y a q\n";
        out << "zh\txue\t学\t1\n"
            << "zh\txue\t穴\t2\n"
            << "zh\tguo\t国\t1\n"
            << "zh\te\t鹅\t1\n"
            << "zh\tei\t诶\t1\n"
            << "zh\tli\t理\t1\n"
            << "zh\tli fa\t理发\t1\n"
            << "cangjie\tonf\t理\t1\n"
            << "cangjie\tonf\t你\t2\n"
            << "s2t\t学\t學\t0\n"
            << "s2t\t国\t國\t0\n"
            << "s2t\t发\t發\t0\n"
            << "s2t\t理发\t理髮\t0\n"
            << "tw\t理髮\t理髪\t0\n"
            << "t2s\t學\t学\t0\n"
            << "t2s\t國\t国\t0\n"
            << "ja\tにほんご\t日本語\t1\n"
            << "ja\tです\tです\t1\n"
            << "ja\tかぞく\t家族\t1\n"
            << "ja\tかな\t仮名\t1\n"
            << "ja\tかな\tかな\t4\n"
            << "ja\tへんかん\t変換\t1\n"
            << "ja\tで\tで\t10\n"
            << "ja\tを\tを\t10\n"
            << "ja\tか\tか\t10\n"
            << "ja\tぎんこう\t銀行\t10\n"
            << "latin\tgithub\tGitHub\t10\n"
            << "latin\tiphone\tiPhone\t10\n"
            << "jpinyin\tけんさ\t検査\t1000\tjiancha\n"
            << "jpinyin\tけいざい\t経済\t1000\tjingji\n"
            << "jpinyin\tもんだい\t問題\t1000\twenti\n"
            << "jpinyin\tごんし\t公私\t1000\tgongsi\n"
            << "jpinyin\tぎんこう\t銀行\t3000\tyinhang\n";
    }
    {
        std::ofstream ff(dir / "PinyinFalseFriends.tsv");
        ff << "公私\t私事\t会社\tかいしゃ\n";
    }
    {
        std::ofstream ke(dir / "KatakanaEnglish.tsv");
        ke << "T\ttaxi\tタクシー\n"
           << "H\tタクシー\t英語: taxi\n";
    }
    const std::string cmd = "\"" + dictc_path + "\" \"" + tsv.string() + "\" \"" + vdict.string() + "\"";
    CHECK(std::system(cmd.c_str()) == 0);
    {
        std::ofstream rad(dir / "vime_radical.dict.yaml");
        rad << "明\triyue\n"
            << "林\tmumu\n";
    }

    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open(vdict.string().c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, 0);
        CHECK(raw);
        std::string json(raw);
        if (!json.starts_with("{\"status\":0,"))
            std::cerr << action << " " << arg << " -> " << json.substr(0, 300) << '\n';
        CHECK(json.starts_with("{\"status\":0,"));
        return json;
    };
    auto contains = [](const std::string &s, std::string_view text) { return s.find(text) != s.npos; };
    auto candidate_index = [](const std::string &json, std::string_view needle) -> int {
        const auto pos = json.find("\"candidates\":[");
        if (pos == json.npos) return -1;
        const auto end = json.find("],\"syllables\"", pos);
        const std::string_view slice = end == json.npos ? std::string_view(json).substr(pos)
                                                        : std::string_view(json).substr(pos, end - pos);
        const std::string pat = "\"text\":\"" + std::string(needle) + "\"";
        const auto hit = slice.find(pat);
        if (hit == slice.npos) return -1;
        int idx = 0;
        for (size_t p = 0; (p = slice.find("\"text\":\"", p)) < hit; p += 8) ++idx;
        return idx;
    };

    send("startInput");
    send("privateInput", "", 0);
    send("setMode", "", 0, 0);
    CHECK(contains(send("type", "huangdf"), "换个地方"));
    send("clearComposition");
    CHECK(contains(send("type", "zhuyaq"), "注意安全"));
    send("clearComposition");
    send("type", "shoujk");
    const auto mixed = send("rankBegin", "", 1000000);
    CHECK(contains(mixed, "\"rankCandidates\":[\"手机壳\",\"手机\""));
    CHECK(contains(mixed, "\"rankMixedCorrections\":2"));
    send("clearComposition");
    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_PINYIN_KANJI | VIME_PREF_KATAKANA | VIME_PREF_TRADITIONAL);

    // DIFF-066: rank_input converts Traditional Chinese candidates to Simplified and Japanese reading to Hiragana.
    send("setMode", "", 0, 0);
    auto zh_xue = send("type", "xue");
    CHECK(contains(zh_xue, "\"text\":\"學\""));
    vime::RankInput zh_job;
    CHECK(vime::rank_input(host.get(), 0, 1000000, zh_job) == VIME_OK);
    CHECK(zh_job.candidates.size() >= 2 && zh_job.candidates[0] == "学");
    send("clearComposition");

    send("setMode", "", 1, 0);
    send("togglePrimaryVariant"); // ア
    send("type", "kana");
    vime::RankInput ja_job;
    CHECK(vime::rank_input(host.get(), 0, 1000000, ja_job) == VIME_OK);
    CHECK(ja_job.reading == "かな");
    send("clearComposition");
    send("togglePrimaryVariant"); // あ

    // J5 & J6: Tier-A jpinyin prefix leads at index 0; narrowed range hides pinyin lookup; backspace clears range then drops 1 letter.
    auto jj = send("type", "jingjiwen");
    CHECK(contains(jj, "\"candidates\":[{\"text\":\"経済\",\"reading\":\"けいざい\",\"consumed\":6"));
    auto jj_rng = send("setRange", "", 4);
    CHECK(!contains(jj_rng, "\"text\":\"経済\""));
    send("clearComposition");
    for (char ch : std::string_view("jiancha")) {
        char buf[2]{ch, 0};
        send("type", buf);
    }
    send("adjustRange", "", -1);
    auto jc_bs = send("backspace");
    CHECK(contains(jc_bs, "\"preedit\":\"jianch\""));
    send("clearComposition");

    // J7: confirmUnit commits only active segment while confirm commits entire remaining composition.
    send("type", "kanahenkann");
    send("setRange", "", 4);
    auto unit_ok = send("confirmUnit");
    CHECK(contains(unit_ok, "\"edits\":[{\"insert\":\"仮名\"}]") && contains(unit_ok, "\"composing\":true") &&
          contains(unit_ok, "\"preedit\":\"へんかん\""));
    auto unit_rest = send("confirm");
    CHECK(contains(unit_rest, "\"edits\":[{\"insert\":\"へんかん\"}]") && contains(unit_rest, "\"composing\":false"));

    // J8: correction metadata JSON + Katakana mode kana typo fallback surface & ordering.
    auto dedu = send("type", "dedu");
    CHECK(contains(dedu, "\"correction\":true") && contains(dedu, "\"correctionKind\":\"neighboringKey\"") &&
          contains(dedu, "\"correctedRoman\":\"desu\"") && contains(dedu, "\"correctionOffset\":2") &&
          contains(dedu, "\"correctionLength\":1") && contains(dedu, "\"correctionRomanUnit\":true"));
    send("clearComposition");
    send("togglePrimaryVariant"); // ア
    auto gaz = send("type", "gazogu");
    CHECK(contains(gaz, "\"text\":\"カゾク\"") && contains(gaz, "\"correction\":true"));
    CHECK(gaz.find("\"text\":\"ガゾグ\"") < gaz.find("\"text\":\"カゾク\""));
    int kz_idx = candidate_index(gaz, "カゾク");
    CHECK(kz_idx >= 0);
    CHECK(contains(send("select", "", kz_idx), "\"insert\":\"カゾク\""));
    send("togglePrimaryVariant"); // あ

    // J10: unchanged literal kana omits reconvert, whereas false-friend equivalent & KatakanaEnglish overlays preserve reconvertCommit.
    auto nhg = send("type", "nihongo");
    int lit_idx = candidate_index(nhg, "にほんご");
    CHECK(lit_idx >= 0);
    auto lit_sel = send("select", "", lit_idx);
    CHECK(contains(lit_sel, "\"insert\":\"にほんご\"") && !contains(lit_sel, "\"reconvert\""));

    auto gs = send("type", "gongsi");
    int eq_idx = candidate_index(gs, "会社");
    CHECK(eq_idx >= 0);
    auto eq_sel = send("select", "", eq_idx);
    CHECK(contains(eq_sel, "\"insert\":\"会社\"") && contains(eq_sel, "\"reconvert\":\"ごんgし\"") &&
          !contains(eq_sel, "\"learningRevision\""));
    send("setLeftContext", "会社");
    auto eq_rc = send("reconvertCommit");
    CHECK(contains(eq_rc, "\"edits\":[{\"delete\":2}]") && contains(eq_rc, "\"composing\":true") &&
          contains(eq_rc, "\"preedit\":\"gongsi\""));
    send("clearComposition");

    auto tx = send("type", "taxi");
    int tx_idx = candidate_index(tx, "タクシー");
    CHECK(tx_idx >= 0);
    auto tx_sel = send("select", "", tx_idx);
    CHECK(contains(tx_sel, "\"insert\":\"タクシー\"") && contains(tx_sel, "\"reconvert\""));
    send("setLeftContext", "タクシー");
    auto tx_rc = send("reconvertCommit");
    CHECK(contains(tx_rc, "\"edits\":[{\"delete\":4}]") && contains(tx_rc, "\"composing\":true"));
    send("clearComposition");

    // Wave 3 + Golden P0/P1 + polish: mixed uppercase English preserves raw preedit without
    // latching shows_pinyin_letters, and yinhang promotes 銀行 with raw preedit "yinhang".
    // B-22 lone-vowel syllable split ("ei" -> ["ei","e"]); B-23 radical lookup stays active when
    // caret moves left; B-25 Shuangpin holds vowel tones; A1-11 contextual Traditional suggestions
    // and Cangjie suggestion_script ignoring Taiwan preference.
    send("configure", "", VIME_PREF_LIVE | VIME_PREF_PINYIN_KANJI | VIME_PREF_SUGGESTIONS);
    send("setMode", "", 1, 0);
    auto gh_ja = send("type", "GitHubde");
    CHECK(contains(gh_ja, "\"preedit\":\"GitHubde\"") && contains(gh_ja, "\"text\":\"GitHubで\""));
    CHECK(contains(send("backspace"), "\"preedit\":\"GitHubd\""));
    CHECK(contains(send("type", "e"), "\"preedit\":\"GitHubde\""));
    CHECK(contains(send("enter"), "\"insert\":\"GitHubde\""));
    auto ip_ja = send("type", "iPhonewo");
    CHECK(contains(ip_ja, "\"preedit\":\"iPhonewo\"") && contains(ip_ja, "\"text\":\"iPhoneを\""));
    send("clearComposition");
    auto u_ja = send("type", "AIka");
    CHECK(contains(u_ja, "\"preedit\":\"AIka\"") && contains(u_ja, "\"text\":\"AIか\""));
    send("clearComposition");
    auto yh_ja = send("type", "yinhang");
    CHECK(contains(yh_ja, "\"preedit\":\"yinhang\"") && contains(yh_ja, "\"text\":\"銀行\""));
    send("clearComposition");

    send("setMode", "", 0, 0);
    send("configure", "", VIME_PREF_SUGGESTIONS);
    auto ei_syl = send("type", "ei");
    CHECK(contains(ei_syl, "\"syllables\":[\"ei\",\"e\""));
    send("clearComposition");

    send("type", "umumu");
    CHECK(contains(send("setCaret", "", 2), "\"text\":\"林\""));
    send("clearComposition");

    send("setMode", "", 0, 2);
    CHECK(contains(send("keyInfo"), "\"holds\":{\"a\":"));

    send("setMode", "", 0, 0);
    send("privateInput", "", 0);
    send("setLeftContext", "");
    send("configure", "", VIME_PREF_TRADITIONAL | VIME_PREF_SUGGESTIONS);
    send("type", "li");
    CHECK(contains(send("select", "", 0), "\"text\":\"髮\""));
    send("clearComposition");

    send("setMode", "", 0, 4);
    send("setLeftContext", "");
    send("configure", "", VIME_PREF_TRADITIONAL_LAYOUTS | VIME_PREF_TAIWAN | VIME_PREF_SUGGESTIONS);
    send("type", "onf");
    auto cj_sugg = send("select", "", 0);
    CHECK(contains(cj_sugg, "\"text\":\"髮\"") && !contains(cj_sugg, "\"text\":\"髪\""));
    send("clearComposition");

    send("setMode", "", 1, 0);
    send("configure", "", VIME_PREF_PINYIN_KANJI | VIME_PREF_SUGGESTIONS);
    CHECK(contains(send("type", "momism"), "\"preedit\":\"もみsm\""));
    send("clearComposition");
}

static void test_chinese_typo_parity(const std::string &dictc_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_typo_host_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    const fs::path pack = dir / "typo.vdict";
    {
        const fs::path tsv = dir / "words.tsv";
        std::ofstream out(tsv);
        out << "zh\tshi\t是\t10\n"
               "zh\tshi\t时\t40\n"
               "zh\tsi\t四\t20\n"
               "zh\thai\t还\t30\n"
               "zh\tzhao\t找\t20\n"
               "zh\tzhong\t中\t20\n"
               "zh\tguo\t国\t25\n"
               "zh\tzhong guo\t中国\t15\n"
               "zh\tming\t明\t30\n"
               "zh\ttian\t天\t30\n"
               "zh\tming tian\t明天\t20\n"
               "zh\tshui\t睡\t40\n"
               "zh\tjiao\t觉\t40\n"
               "zh\tle\t了\t20\n"
               "zh\tshui jiao\t睡觉\t18\n"
               "zh\two\t我\t15\n"
               "zh\txian zai\t现在\t20\n"
               "zh\two xian zai\t我现在\t12\n"
               "zh\tshen me\t什么\t18\n"
               "zh\tshi yong\t使用\t22\n"
               "zh\tshu ru fa\t输入法\t25\n"
               "zh\tni\t你\t15\n"
               "zh\thao\t好\t15\n"
               "zh\tni hao\t你好\t10\n"
               "zh\txi\t西\t25\n"
               "zh\tan\t安\t25\n"
               "zh\txi an\t西安\t15\n"
               "zh\txian\t先\t80\n"
               "zh\txin\t新\t20\n"
               "zh\txin an\t新安\t80\n"
               "zh\tlve\t略\t20\n"
               "zh\tju\t句\t20\n"
               "zh\tnv\t女\t20\n"
               "zh\tci\t次\t15\n"
               "zh\tme\t么\t15\n"
               "nineKey\tni hao\t你好\t10\t64 426\n";
        std::ofstream rad(dir / "vime_radical.dict.yaml");
        rad << "略\tlve\n"
               "句\tjv\n"
               "女\tnv\n";
    }
    const std::string cmd = "\"" + dictc_path + "\" \"" + (dir / "words.tsv").string() + "\" \"" + pack.string() + "\"";
    CHECK(std::system(cmd.c_str()) == 0);
    const fs::path store_path = dir / "personal.vusr";
    vime_host *host = vime_host_open_with_store(pack.c_str(), nullptr, store_path.c_str());
    CHECK(host);
    struct Closer { vime_host *h; ~Closer() { vime_host_close(h); } } close{host};
    auto contains = [](const std::string &haystack, std::string_view needle) {
        return haystack.find(needle) != haystack.npos;
    };
    auto candidate_index = [](const std::string &json, std::string_view needle) -> int {
        const auto pos = json.find("\"candidates\":[");
        if (pos == json.npos) return -1;
        const auto end = json.find("],\"syllables\"", pos);
        const std::string_view slice = end == json.npos ? std::string_view(json).substr(pos)
                                                        : std::string_view(json).substr(pos, end - pos);
        const std::string pat = "\"text\":\"" + std::string(needle) + "\"";
        const auto hit = slice.find(pat);
        if (hit == slice.npos) return -1;
        int idx = 0;
        for (size_t p = 0; (p = slice.find("\"text\":\"", p)) < hit; p += 8) ++idx;
        return idx;
    };
    auto send = [&](const char *name, const char *text = "", int32_t value = 0, int32_t extra = 0,
                    uint64_t rev = 0, vime_status expected = VIME_OK) {
        const char *json = vime_host_send(host, name, value, extra, text, rev);
        CHECK(json);
        std::string out(json);
        CHECK(out.find("\"status\":" + std::to_string(expected)) != out.npos);
        return out;
    };

    send("startInput");
    send("privateInput", "", 0);
    send("setMode", "", 0, 0);

    // 1. chineseCharacterReadings
    auto cr = send("chineseCharacterReadings");
    CHECK(contains(cr, "\"reading\":") && contains(cr, "是\\u0009shi\\u0009") &&
          contains(cr, "好\\u0009hao\\u0009"));

    // 2. lookupSpellings (fullPinyin & nineKey)
    auto ls = send("lookupSpellings", "wo'xianzai'shenme\nhsi", 4, 0);
    CHECK(contains(ls, "\"spelling\":\"wo'xianzai'shenme\"") && contains(ls, "\"genuine\":\"我现在什么\"") &&
          contains(ls, "\"coversInput\":true") && contains(ls, "\"sentence\":true"));
    auto ls_nk = send("lookupSpellings", "64426", 4, 1);
    CHECK(contains(ls_nk, "\"spelling\":\"64426\"") && contains(ls_nk, "\"genuine\":\"你好\""));

    // 3. state() emits openRaw / genuine / sentence + setSentenceCorrection leads & non-lead + stale guard
    auto f15 = send("type", "woxianzaishenem");
    CHECK(contains(f15, "\"openRaw\":\"woxianzaishenem\"") && contains(f15, "\"text\":\"我现在什么\""));
    send("clearComposition");

    auto clean_f = send("type", "woxianzaishenme");
    CHECK(contains(clean_f, "\"openRaw\":\"woxianzaishenme\"") && contains(clean_f, "\"genuine\":\"我现在什么\"") &&
          contains(clean_f, "\"sentence\":true"));
    const uint64_t clean_rev = revision(clean_f);
    send("setSentenceCorrection", "什么现在我\two xian zai", 1, 0, clean_rev + 1, VIME_STALE);
    auto sc_lead = send("setSentenceCorrection", "我现在试试\two xian zai shi shi", 1, 0, clean_rev);
    CHECK(candidate_index(sc_lead, "我现在试试") == 0 && contains(sc_lead, "\"correction\":true"));
    const uint64_t lead_rev = revision(sc_lead);
    auto sc_second = send("setSentenceCorrection", "我现在找找\two xian zai zhao zhao", 0, 0, lead_rev);
    CHECK(candidate_index(sc_second, "我现在找找") == 1 && !contains(sc_second, "我现在试试"));
    auto next_k = send("type", "a");
    CHECK(!contains(next_k, "我现在找找"));
    send("clearComposition");

    // 3b. setGenerated: model sentences under the typed keys. The first may
    // lead, but not over a leading sentence correction; the rest follow the
    // lead; both overlays survive each other's refresh; selecting commits.
    {
        auto typed = send("type", "woxianzaishenme");
        const uint64_t rev0 = revision(typed);
        send("setGenerated", "我现在审美", 1, 0, rev0 + 1, VIME_STALE);
        auto gen = send("setGenerated", "我现在审美\n我县在什么", 1, 0, rev0);
        CHECK(candidate_index(gen, "我现在审美") == 0 && candidate_index(gen, "我县在什么") == 1 &&
              contains(gen, "\"generated\":true"));
        auto both = send("setSentenceCorrection", "我现在试试\two xian zai shi shi", 1, 0, revision(gen));
        CHECK(candidate_index(both, "我现在试试") == 0 && candidate_index(both, "我现在审美") >= 1 &&
              candidate_index(both, "我县在什么") >= 1);
        auto picked = send("select", "", candidate_index(both, "我县在什么"), 0, revision(both));
        CHECK(contains(picked, "\"insert\":\"我县在什么\"") && contains(picked, "\"composing\":false"));
        auto again = send("type", "woxianzaishenme");
        CHECK(candidate_index(again, "我县在什么") < 0);
        send("clearComposition");
    }

    // 4. u-mode radical [jqxy]v <-> [jqxy]u and [nl]ve <-> [nl]ue
    CHECK(contains(send("type", "ulue"), "\"text\":\"略\""));
    send("clearComposition");
    CHECK(contains(send("type", "ulve"), "\"text\":\"略\""));
    send("clearComposition");
    CHECK(contains(send("type", "ujv"), "\"text\":\"句\""));
    send("clearComposition");
    CHECK(contains(send("type", "unv"), "\"text\":\"女\""));
    send("clearComposition");

    // 5. refresh_leading uses spaced preedit ("xian" -> "xi'an" -> anchor "xi", exact ["xian","xia","xi"])
    auto xn = send("type", "xian");
    CHECK(contains(xn, "\"syllable\":\"xi\"") && contains(xn, "\"syllables\":[\"xian\",\"xia\",\"xi\""));
    send("clearComposition");

    // 6. Retroflex + typo ("hsi" -> both "是" and "四"), long 26-key typo, 3-key learning under corrected reading
    send("configure", "", VIME_PREF_RETROFLEX);
    auto hsi_fuz = send("type", "hsi");
    CHECK(candidate_index(hsi_fuz, "是") == 0 && candidate_index(hsi_fuz, "四") >= 0);
    send("clearComposition");
    send("configure", "", 0);

    auto l26 = send("type", "woxianzaishiyonghsishurufa");
    CHECK(candidate_index(l26, "我现在使用是输入法") == 0);
    send("clearComposition");

    auto oov_mix = send("type", "woxianzaivimeshurufa");
    CHECK(candidate_index(oov_mix, "我现在vime输入法") == 0);
    send("clearComposition");

    // Learning on corrected "hsi" records under canonical "shi"
    auto hsi = send("type", "hsi");
    const int idx_shi2 = candidate_index(hsi, "时");
    CHECK(idx_shi2 >= 0);
    auto sel_hsi = send("select", "", idx_shi2);
    auto lr_pos = sel_hsi.find("\"learningRevision\":");
    CHECK(lr_pos != sel_hsi.npos);
    uint64_t lrev = std::stoull(sel_hsi.substr(lr_pos + 19));
    send("acknowledge", "99", 0, 0, lrev);
    auto shi_after = send("type", "shi");
    CHECK(candidate_index(shi_after, "时") == 0);
    send("clearComposition");

    fs::remove_all(dir);
}
