#include <vime/vime.h>
#include <vime/host.h>
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <memory>
#include <string>
#include <string_view>

namespace fs = std::filesystem;

#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)

static void test_matrix_closure(const char *dict_path);

static uint64_t revision(const std::string &json) {
    constexpr std::string_view token = "\"revision\":";
    auto at = json.find(token);
    CHECK(at != json.npos);
    return std::stoull(json.substr(at + token.size()));
}

int main(int argc, char **argv) {
    CHECK(argc == 2);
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
    send("expandedCandidates", "", 1);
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
        {3, "ㄋㄧˇㄏㄠˇ", 2, 3, "ˇ", "ㄋㄧˇㄏㄠ", "ㄋㄧˇㄏㄠˇ"},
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
