#include <vime/host.h>
#include <vime/vime.h>
#include "android_commands.hpp"
#include "exclusions.hpp"
#include "korean_next.hpp"
#include "false_friends.hpp"
#include "katakana_english.hpp"
#include "radical.hpp"
#include "sent_message.hpp"
#include "template.hpp"
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <string>
#include <string_view>

#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)

namespace fs = std::filesystem;

static bool contains(const std::string &s, std::string_view sub) { return s.find(sub) != s.npos; }

static void test_templates() {
    std::tm tm{};
    tm.tm_year = 2026 - 1900;
    tm.tm_mon = 12 - 1;
    tm.tm_mday = 13;
    tm.tm_hour = 9;
    tm.tm_min = 5;
    tm.tm_sec = 7;
    tm.tm_wday = 0; // Sunday
    CHECK(vime::phrase_template::contains_variable("hello {date}"));
    CHECK(!vime::phrase_template::contains_variable("hello {world}"));
    CHECK(vime::phrase_template::expand("Today: {date} {time}", tm, false) == "Today: 2026-12-13 09:05");
    CHECK(vime::phrase_template::expand("{date:yyyy年M月d日(E)}", tm, true) == "2026年12月13日(日)");
    CHECK(vime::phrase_template::expand("{date:yyyy年M月d日(EEEE)} {time:a h:mm}", tm, false) ==
          "2026年12月13日(星期日) 上午 9:05");
    CHECK(vime::phrase_template::expand("{date:L月d日(E)} {time:K時m分} {date:G}", tm, true) ==
          "12月13日(日) 9時5分 令和");
    CHECK(vime::phrase_template::expand("{unknown} {date:}", tm, false) == "{unknown} {date:}");
}

static void test_katakana_english() {
    vime::KatakanaEnglishTable table;
    table.parse("H\tタクシー\ttaxi\nH\tコンピューター\tcomputer\nT\ttaxi\tタクシー\nT\tgame\tゲーム\n");
    CHECK(!table.empty());
    CHECK(table.hint("タクシー") == "taxi");
    CHECK(table.first_katakana("Taxi") == "タクシー");
    CHECK(table.first_katakana("game") == "ゲーム");
    CHECK(!vime::KatakanaEnglishTable::is_plausible_romaji("たxい"));
    CHECK(!vime::KatakanaEnglishTable::is_plausible_romaji("こmぷてr"));
    CHECK(vime::KatakanaEnglishTable::is_plausible_romaji("げめ"));
    CHECK(vime::KatakanaEnglishTable::is_plausible_romaji("まいl"));
}

static void test_exclusions_unit() {
    auto bytes = vime::ExclusionList::encode_table({"alpha", "abc"}, {"xab"});
    vime::ExclusionList list;
    CHECK(list.load_bytes(bytes.data(), bytes.size()));
    CHECK(list.matches("alpha"));
    CHECK(list.matches("my ALPHA word"));
    CHECK(list.matches("ＡＬＰＨＡ"));
    CHECK(list.matches("abc"));
    // Everyday word "xab" (0..3) cuts through short match "abc" (1..4, len <= 3).
    CHECK(!list.matches("xabc"));
    CHECK(!list.matches("normal"));

    auto nfc_bytes = vime::ExclusionList::encode_table({"バ"}, {});
    vime::ExclusionList nfd_list;
    CHECK(nfd_list.load_bytes(nfc_bytes.data(), nfc_bytes.size()));
    CHECK(nfd_list.matches("ハ\xE3\x82\x99"));
}

static void test_host_integration(const char *demo_vdict) {
    auto tmp = fs::temp_directory_path() / "vime-native-feature-test";
    std::error_code ec;
    fs::remove_all(tmp, ec);
    fs::create_directories(tmp);
    struct Cleanup {
        fs::path dir;
        ~Cleanup() { std::error_code e; fs::remove_all(dir, e); }
    } cleanup{tmp};

    auto dict_copy = tmp / "native.vdict";
    fs::copy_file(demo_vdict, dict_copy, fs::copy_options::overwrite_existing);
    {
        std::ofstream out(tmp / "KatakanaEnglish.tsv", std::ios::binary);
        out << "H\tタクシー\ttaxi\nH\tコンピューター\tcomputer\n"
            << "T\ttaxi\tタクシー\nT\tcomputer\tコンピューター\nT\tgame\tゲーム\n"
            << "T\tbeef\tビーフ\nT\tkyou\tキョウ英語\n";
    }
    {
        std::ofstream out(tmp / "PinyinFalseFriends.tsv", std::ios::binary);
        out << "# test false friend\n図書館\t图书馆示例\t本屋\tほんや\n";
    }
    {
        std::ofstream out(tmp / "vime_radical.dict.yaml", std::ios::binary);
        out << "---\nname: vime_radical\n...\n你\tren er\n好\tnv zi\n\xE2\xBA\x81\txi he\n䶮\txi he\n你\txi he\n";
    }
    {
        auto bytes = vime::ExclusionList::encode_table({"尼"}, {});
        std::ofstream out(tmp / "LearningExclusions.bin", std::ios::binary);
        out.write(reinterpret_cast<const char *>(bytes.data()), std::streamsize(bytes.size()));
    }
    {
        auto bytes = vime::ExclusionList::encode_table({"去北京交通广播"}, {});
        std::ofstream out(tmp / "PredictionBlocklist.bin", std::ios::binary);
        out.write(reinterpret_cast<const char *>(bytes.data()), std::streamsize(bytes.size()));
    }
    {
        auto bytes = vime::ExclusionList::encode_table({"한글"}, {});
        std::ofstream out(tmp / "PredictionBlocklistKorean.bin", std::ios::binary);
        out.write(reinterpret_cast<const char *>(bytes.data()), std::streamsize(bytes.size()));
    }

    {
        // VKL1 with one continuation. A truncated table must fail closed.
        std::string word = "감사합니다";
        std::vector<uint8_t> bytes(64, 0);
        auto put = [&](size_t offset, uint64_t value, size_t width = 4) {
            for (size_t i = 0; i < width; ++i) bytes[offset+i] = uint8_t(value >> (8*i));
        };
        put(0, 0x314c4b56); put(4, 1); put(8, 1); put(12, 1);
        put(16, 32); put(20, 48); put(24, 64); put(38, word.size(), 2);
        std::string previous = "정말";
        put(48, vime::ExclusionList::siphash24(reinterpret_cast<const uint8_t *>(previous.data()),
            previous.size(), 0x564B4C314B4F5230ULL, 0x9E3779B97F4A7C15ULL), 8);
        bytes.insert(bytes.end(), word.begin(), word.end());
        vime::KoreanNext table;
        CHECK(!table.load(std::span(bytes).first(bytes.size() - 1)));
        CHECK(table.load(bytes));
        std::ofstream out(tmp / "KoreanLexicon.bin", std::ios::binary);
        out.write(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    }

    // Prepare a personal store with a {date} template shortcut in Chinese and Japanese.
    auto store_path = (tmp / "user.vusr").string();
    {
        vime_store *raw = nullptr;
        CHECK(vime_store_open(store_path.c_str(), &raw) == VIME_OK);
        vime_user_event ev[2]{};
        ev[0] = {1, VIME_ZH, VIME_REGISTERED, "rqmb", "rq mb", "日期:{date}", 1};
        ev[1] = {2, VIME_JA, VIME_SHORTCUT, "ひづけ", "ひづけ", "日付:{date:yyyy/MM/dd}", 1};
        uint32_t applied = 0;
        CHECK(vime_store_apply(raw, ev, 2, &applied) == VIME_OK && applied == 2);
        vime_store_close(raw);
    }

    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open_with_store(dict_copy.c_str(), nullptr, store_path.c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0,
                    uint64_t token = 0, int status = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, token);
        CHECK(raw);
        std::string json = raw;
        CHECK(json.starts_with("{\"status\":" + std::to_string(status) + ","));
        return json;
    };

    // 1. User dictionary {date} template expansion in Chinese and Japanese.
    send("startInput");
    send("privateInput", "", 0);
    send("setMode", "", 0, 0);
    send("setDate", "", 20261213);
    auto zh_tpl = send("type", "rqmb");
    CHECK(contains(zh_tpl, "\"text\":\"日期:2026-12-13\""));
    CHECK(contains(send("select", "", 0), "\"insert\":\"日期:2026-12-13\""));

    // A registered word after chosen words keeps them (你 then 日期:…).
    auto index_of = [](const std::string &json, const std::string &text) {
        int n = 0;
        for (size_t at = json.find("\"candidates\":["); (at = json.find("{\"text\":", at)) != json.npos; ++at, ++n)
            if (json.compare(at + 8, text.size() + 2, "\"" + text + "\"") == 0) return n;
        return -1;
    };
    auto both = send("type", "nirqmb");
    const int lead = index_of(both, "你");
    if (lead < 0) std::cerr << both.substr(0, 600) << '\n';
    CHECK(lead >= 0);
    auto rest = send("select", "", lead);
    const int phrase = index_of(rest, "日期:2026-12-13");
    CHECK(phrase >= 0);
    CHECK(contains(send("select", "", phrase), "\"insert\":\"你日期:2026-12-13\""));

    send("setMode", "", 1, 0);
    send("setDate", "", 20261213);
    auto ja_tpl = send("type", "hiduke");
    CHECK(contains(ja_tpl, "\"text\":\"日付:2026/12/13\""));
    CHECK(contains(send("select", "", 0), "\"insert\":\"日付:2026/12/13\""));

    // 2. Japanese time & year/era special candidates (いま / ことし / きょねん / らいねん).
    CHECK(contains(send("type", "ima"), ":"));
    send("clearComposition");
    auto kotoshi = send("type", "kotoshi");
    CHECK(contains(kotoshi, "\"text\":\"2026年\"") && contains(kotoshi, "\"text\":\"令和8年\""));
    send("clearComposition");
    auto kyonen = send("type", "kyonen");
    CHECK(contains(kyonen, "\"text\":\"2025年\"") && contains(kyonen, "\"text\":\"令和7年\""));
    send("clearComposition");
    auto rainen = send("type", "rainen");
    CHECK(contains(rainen, "\"text\":\"2027年\"") && contains(rainen, "\"text\":\"令和9年\""));
    send("clearComposition");

    // 3. Japanese KatakanaEnglish loanword candidate + hint.
    send("configure", "", VIME_PREF_KATAKANA);
    auto computer = send("type", "computer");
    CHECK(contains(computer, "\"candidates\":[{\"text\":\"コンピューター\""));
    CHECK(contains(computer, "\"hint\":\"computer\""));
    CHECK(contains(send("select", "", 0), "\"insert\":\"コンピューター\""));
    auto taxi = send("type", "taxi");
    CHECK(contains(taxi, "\"text\":\"タクシー\"") && contains(taxi, "\"hint\":\"taxi\""));
    send("clearComposition");
    // Plausible-romaji English with only a literal fallback promotes katakana to lead.
    auto beef = send("type", "beef");
    CHECK(contains(beef, "\"candidates\":[{\"text\":\"ビーフ\""));
    send("clearComposition");
    // Plausible-romaji English with real Japanese dictionary leads includes katakana in rankBegin
    // and promotes it to rank 0 when model scoring prefers it.
    auto kyou_ke = send("type", "kyou");
    CHECK(!contains(kyou_ke, "\"candidates\":[{\"text\":\"キョウ英語\""));
    CHECK(contains(kyou_ke, "\"text\":\"キョウ英語\""));
    auto rb = send("rankBegin", "", 500000);
    CHECK(contains(rb, "\"rankCandidates\":[") && contains(rb, "\"キョウ英語\""));
    size_t rev_pos = rb.find("\"revision\":");
    CHECK(rev_pos != std::string::npos);
    uint64_t rb_rev = std::stoull(rb.substr(rev_pos + 11));
    size_t cnt_pos = rb.find("\"rankCount\":");
    CHECK(cnt_pos != std::string::npos);
    int rb_cnt = std::stoi(rb.substr(cnt_pos + 12));
    CHECK(rb_cnt >= 3);
    std::string rank_costs;
    for (int i = 0; i < rb_cnt; ++i) {
        if (i) rank_costs += ",";
        rank_costs += (i == rb_cnt - 1) ? "0" : std::to_string((i + 1) * 1000000);
    }
    auto rf = send("rankFinish", rank_costs.c_str(), 0, 0, rb_rev);
    CHECK(contains(rf, "\"candidates\":[{\"text\":\"キョウ英語\""));
    send("clearComposition");
    send("configure", "", 0);
    auto comp_off = send("type", "computer");
    CHECK(!contains(comp_off, "コンピューター"));
    send("clearComposition");

    // 4. Learning exclusions suppress learning under VIME_PREF_REGION_CN without blocking typing.
    send("setMode", "", 0, 0);
    send("configure", "", 0);
    send("type", "ni");
    auto learn_ok = send("select", "", 1); // "尼"
    CHECK(contains(learn_ok, "\"insert\":\"尼\"") && contains(learn_ok, "\"learningRevision\":"));
    send("configure", "", VIME_PREF_REGION_CN);
    send("type", "ni");
    auto learn_suppressed = send("select", "", 1); // "尼"
    CHECK(contains(learn_suppressed, "\"insert\":\"尼\"") && !contains(learn_suppressed, "\"learningRevision\":"));

    // 5. Prediction blocklist filters unasked Korean completion while preserving direct assembly.
    send("setMode", "", 2, 0);
    auto ko = send("type", "ㅎㅏㄴ");
    CHECK(contains(ko, "\"text\":\"한\"") && !contains(ko, "\"text\":\"한글\""));
    send("clearComposition");

    // 6. Chinese lunar calendar (nl / nongli), including leap month and traditional 臘/閏.
    send("setMode", "", 0, 0);
    send("configure", "", 0);
    send("setDate", "", 20261213);
    CHECK(contains(send("type", "nl"), "\"text\":\"丙午年冬月初五\""));
    send("clearComposition");
    send("setDate", "", 20250725);
    CHECK(contains(send("type", "nongli"), "\"text\":\"乙巳年闰六月初一\""));
    send("clearComposition");
    send("configure", "", VIME_PREF_TRADITIONAL);
    CHECK(contains(send("type", "nl"), "\"text\":\"乙巳年閏六月初一\""));
    send("clearComposition");
    send("setDate", "", 20270205);
    CHECK(contains(send("type", "nl"), "\"text\":\"丙午年臘月廿九\""));
    send("clearComposition");

    // 7. Chinese full-pinyin abbreviations (VIME_INITIALS) and mixed English (VIME_MIXED_ENGLISH).
    send("configure", "", 0);
    CHECK(contains(send("type", "nh"), "\"text\":\"你好\""));
    send("clearComposition");
    CHECK(contains(send("type", "nihaohello"), "\"text\":\"你好hello\""));
    send("clearComposition");

    // 8. Japanese pinyin ruby reading + false friends annotation & equivalent overlay.
    send("setMode", "", 1, 0);
    send("configure", "", VIME_PREF_PINYIN_KANJI | VIME_PREF_NO_JA_NUMBERS);
    auto ff = send("type", "tushuguan");
    CHECK(contains(ff, "\"text\":\"図書館\"") && !contains(ff, "\"ruby\":\"としょかん\"") &&
          contains(ff, "\"note\":\"としょかん · 日语义：图书馆示例\""));
    CHECK(contains(ff, "\"text\":\"本屋\"") && contains(ff, "\"note\":\"ほんや · 日语说法\"") &&
          !contains(ff, "\"ruby\":\"ほんや\""));
    CHECK(!contains(ff, "\"convertsNumbers\":true"));
    send("clearComposition");

    // 9. Post-composition next-word suggestions (Japanese) + selection + dismissSuggestions.
    send("configure", "", VIME_PREF_SUGGESTIONS);
    send("type", "nihon");
    auto after_nihon = send("select", "", 0);
    CHECK(contains(after_nihon, "\"insert\":\"日本\"") && contains(after_nihon, "\"composing\":false") &&
          contains(after_nihon, "\"strip\":true") && contains(after_nihon, "\"text\":\"を\"") &&
          contains(after_nihon, "\"suggestion\":true"));
    CHECK(contains(send("select", "", 0), "\"insert\":\"を\""));
    send("type", "nihon");
    send("select", "", 0);
    auto dismissed = send("dismissSuggestions");
    CHECK(contains(dismissed, "\"candidates\":[]") && contains(dismissed, "\"strip\":false"));

    // 9a. A longer word over the committed tail is offered as a replacement
    // (日本 -> 日本語): picking it deletes the tail and inserts the word, and
    // a text that no longer ends with the tail makes it stale.
    {
        auto index_of = [&](const std::string &frame, std::string_view text) {
            auto list = frame.substr(frame.find("\"candidates\":["));
            auto at = list.find(std::string("{\"text\":\"") + std::string(text) + "\"");
            CHECK(at != list.npos);
            int index = 0;
            for (size_t i = list.find("{\"text\":"); i < at; i = list.find("{\"text\":", i + 1)) ++index;
            return index;
        };
        send("type", "nihon");
        auto offered = send("select", "", 0);
        CHECK(contains(offered, "\"text\":\"日本語\",\"reading\":\"\",\"consumed\":0,\"flags\":" +
                       std::to_string(VIME_COMPLETION) + ",\"suggestion\":true,\"replace\":\"日本\"}"));
        CHECK(contains(offered, "\"text\":\"を\"") && !contains(offered, "\"text\":\"を\",\"reading\":\"\",\"consumed\":0,\"flags\":" +
                       std::to_string(VIME_COMPLETION) + ",\"suggestion\":true,\"replace\""));
        send("setLeftContext", "日本");
        auto replaced = send("select", "", index_of(offered, "日本語"));
        CHECK(contains(replaced, "\"edits\":[{\"delete\":2},{\"insert\":\"日本語\"}]"));
        send("type", "nihon");
        auto again = send("select", "", 0);
        send("setLeftContext", "日本で");
        send("select", "", index_of(again, "日本語"), 0, 0, VIME_STALE);
        send("dismissSuggestions");
        send("setLeftContext", "");
    }

    // 9b. A picked suggestion is remembered after its sentence: recalled at
    // once in the same context, scored higher with each pick, kept across
    // reopening, and gone after clearing Japanese learning. Nothing without
    // a context, and nothing in another sentence.
    {
        auto pick_after_nihon = [&] {
            send("type", "nihon");
            send("select", "", 0);
            send("setLeftContext", "日本");
            CHECK(contains(send("select", "", 0), "\"insert\":\"を\""));
        };
        auto score_of = [&](const std::string &frame) {
            constexpr std::string_view key = "\"text\":\"を\",\"score\":";
            auto at = frame.find(key);
            CHECK(at != frame.npos);
            return std::stod(frame.substr(at + key.size()));
        };
        send("clearLearning", "ja");
        send("setLeftContext", "");
        send("type", "nihon");
        send("select", "", 0);
        send("select", "", 0);
        send("setLeftContext", "日本");
        CHECK(contains(send("nextWordScores", "を"), "\"remembered\":[]"));
        pick_after_nihon();
        send("setLeftContext", "日本");
        auto once = send("nextWordScores", "を\nが");
        CHECK(contains(once, "\"remembered\":[\"を\"]") && contains(once, "\"text\":\"が\",\"score\":0.0000"));
        pick_after_nihon();
        send("setLeftContext", "日本");
        auto twice = send("nextWordScores", "を");
        CHECK(contains(twice, "\"remembered\":[\"を\"]") && score_of(twice) > score_of(once));
        auto unlisted = send("nextWordScores", "");
        CHECK(contains(unlisted, "\"scores\":[{\"text\":\"を\",\"score\":"));
        send("setLeftContext", "東京");
        CHECK(contains(send("nextWordScores", "を"), "\"remembered\":[]"));
        {
            std::unique_ptr<vime_host, decltype(&vime_host_close)> reopened(
                vime_host_open_with_store(dict_copy.c_str(), nullptr, store_path.c_str()), vime_host_close);
            CHECK(reopened);
            vime_host_send(reopened.get(), "startInput", 0, 0, "", 0);
            vime_host_send(reopened.get(), "privateInput", 0, 0, "", 0);
            vime_host_send(reopened.get(), "setMode", 1, 0, "", 0);
            vime_host_send(reopened.get(), "setLeftContext", 0, 0, "日本", 0);
            std::string frame = vime_host_send(reopened.get(), "nextWordScores", 0, 0, "を", 0);
            CHECK(contains(frame, "\"remembered\":[\"を\"]"));
        }
        send("clearLearning", "ja");
        send("setLeftContext", "日本");
        CHECK(contains(send("nextWordScores", "を"), "\"remembered\":[]"));
        send("setLeftContext", "");
    }

    // Suggestions must not invalidate reconvertCommit / backspace-undo receipt.
    send("configure", "", VIME_PREF_SUGGESTIONS | VIME_PREF_UNDO_CONVERSION);
    send("type", "nihon");
    auto with_sug = send("select", "", 0);
    CHECK(contains(with_sug, "\"reconvert\":\"にほn\"") && contains(with_sug, "\"text\":\"を\""));
    send("setLeftContext", "日本");
    auto undone = send("backspace");
    CHECK(contains(undone, "\"delete\":2") && contains(undone, "\"preedit\":\"にほn\"") &&
          contains(undone, "\"composing\":true"));
    send("clearComposition");

    // 10. Chinese u-mode radical lookup with reading note and VIME_PREF_NO_RADICAL toggle.
    send("setMode", "", 0, 0);
    send("configure", "", 0);
    auto rad = send("type", "urener");
    CHECK(contains(rad, "\"text\":\"你\"") && contains(rad, "\"note\":\"ni\"") &&
          contains(rad, "\"text\":\"urener\"") && contains(rad, "\"syllables\":[]"));
    auto revision = [](const std::string &frame) {
        constexpr std::string_view key = "\"revision\":";
        auto pos = frame.find(key);
        CHECK(pos != frame.npos);
        return std::stoull(frame.substr(pos + key.size()));
    };
    auto token = revision(rad);
    CHECK(token && revision(send("state")) == token);
    send("rankBegin", "", 1000000, 0, token, VIME_UNSUPPORTED);
    CHECK(contains(send("select", "", 0, 0, token), "\"insert\":\"你\""));
    token = revision(send("type", "urener"));
    auto rad_off = send("configure", "", VIME_PREF_NO_RADICAL);
    CHECK(revision(rad_off) != token);
    send("select", "", 0, 0, token, VIME_STALE);
    CHECK(!contains(rad_off, "\"text\":\"你\"") && contains(rad_off, "\"text\":\"urener\""));
    send("clearComposition");
    send("configure", "", 0);
    auto rad_xi = send("type", "uxihe");
    CHECK(contains(rad_xi, "\"candidates\":[{\"text\":\"你\"") &&
          !contains(rad_xi, "\xE2\xBA\x81") &&
          rad_xi.find("\"text\":\"你\"") < rad_xi.find("\"text\":\"uxihe\"") &&
          rad_xi.find("\"text\":\"uxihe\"") < rad_xi.find("\"text\":\"䶮\""));
    send("clearComposition");
    send("configure", "", VIME_PREF_TRADITIONAL | VIME_PREF_SUGGESTIONS);
    send("type", "zhong");
    CHECK(contains(send("select"), "\"text\":\"國\""));
    send("configure", "", 0);

    // Inline emoji share the same displayed indices on the strip and in the grid.
    auto single = send("type", "xian");
    CHECK(contains(single, "⏩") && !contains(send("expandedCandidates", "", 4), "⏩"));
    send("clearComposition");
    auto hello = send("type", "nihao");
    CHECK(contains(hello, "🙋") && hello.find("👋") < hello.find("尼号") && hello.find("尼号") < hello.find("🙋"));
    CHECK(!contains(send("expandedCandidates", "", 5), "🙋"));
    CHECK(contains(send("select", "", 4, 0, revision(hello)), "\"insert\":\"尼号\""));
    hello = send("type", "nihao");
    CHECK(contains(send("select", "", 3, 0, revision(hello)), "\"insert\":\"👋\""));
    send("type", "nihao");
    CHECK(!contains(send("setCaret", "", 2), "👋"));
    send("clearComposition");

    // Context can come from the editor or from consecutive local selections.
    send("configure", "", VIME_PREF_SUGGESTIONS);
    auto transport = [&]() {
        send("type", "jiaotong");
        return send("select");
    };
    auto first = [](const std::string &frame, const std::string &word) {
        return contains(frame, "\"candidates\":[{\"text\":\"" + word + "\"");
    };
    CHECK(first(transport(), "运输"));
    send("type", "jiaotong");
    send("setLeftContext", "前往上海jiaotong");
    auto contextual = send("select");
    CHECK(first(contextual, "大学") && contains(contextual, "\"text\":\"运输\""));
    CHECK(contains(send("select", "", 0, 0, revision(contextual)), "\"insert\":\"大学\""));
    send("type", "shanghai");
    auto city = send("select");
    CHECK(first(city, "交通"));
    auto line = send("select", "", 0, 0, revision(city));
    CHECK(first(line, "大学") && contains(line, "\"insert\":\"交通\""));
    send("select", "", 0, 0, revision(city), VIME_STALE);
    CHECK(contains(send("select", "", 0, 0, revision(line)), "\"insert\":\"大学\""));
    send("setLeftContext", "上海");
    send("backspace");
    CHECK(first(transport(), "运输"));
    send("setLeftContext", "上海。");
    CHECK(first(transport(), "运输"));
    send("setLeftContext", "北京");
    auto radio = transport();
    CHECK(first(radio, "运输") && contains(radio, "\"text\":\"广播\""));
    send("setLeftContext", "去北京");
    CHECK(!contains(transport(), "\"text\":\"广播\""));
    send("setLeftContext", "上海");
    send("hostChanged");
    CHECK(first(transport(), "运输"));
    send("setLeftContext", "上海");
    send("privateInput", "", 1);
    CHECK(contains(transport(), "\"candidates\":[]"));
    send("privateInput", "", 0);
    CHECK(first(transport(), "运输"));
    send("configure", "", 0);
    CHECK(contains(transport(), "\"candidates\":[]"));

    // Korean word boundaries, next-word selection and privacy.
    send("startInput");
    send("setMode", "", 2);
    send("configure", "", VIME_PREF_SUGGESTIONS);
    send("type", "ㅈㅓㅇㅁㅏㄹ");
    auto secret = send("space");
    CHECK(contains(secret, "\"insert\":\"정말 \"") && contains(secret, "\"candidates\":[]"));
    send("privateInput", "", 0);
    auto restore_source = send("type", "ㅈㅓㅇㅁㅏㄹ");
    send("space");
    send("restore", "정말", 0, 0, revision(restore_source), VIME_STALE);
    auto restored = send("restore", "정말 ", 0, 0, revision(restore_source));
    CHECK(contains(restored, "\"delete\":3") && contains(restored, "\"preedit\":\"정말\""));
    auto source = send("state");
    auto suggested = send("space");
    CHECK(contains(suggested, "\"text\":\"감사합니다\"") && contains(suggested, "\"learningRevision\""));
    CHECK(revision(suggested) != revision(source));
    send("select", "", 0, 0, revision(source), VIME_STALE);
    CHECK(contains(send("select", "", 0, 0, revision(suggested)), "\"insert\":\"감사합니다 \""));
    send("type", "ㅎㅏㄴㄱㅡㄹ");
    CHECK(contains(send("enter"), R"("edits":[{"insert":"한글"},{"return":true}])"));
    send("type", "ㅗㄷㅣㅣㅐ");
    auto english = send("select", "", 0);
    CHECK(contains(english, "\"insert\":\"hello \"") && !contains(english, "\"learningRevision\""));
    send("type", "ㅗㄷㅣㅣㅐ");
    CHECK(contains(send("space"), "\"insert\":\"ㅗ디ㅣㅐ \""));
    send("configure", "", 0);
    send("type", "ㅈㅓㅇㅁㅏㄹ");
    CHECK(contains(send("space"), "\"candidates\":[]"));

    // 11. SentMessage tracks last sent chat message and clears on ownDeletion or doc change.
    vime::SentMessage sent;
    auto t0 = std::chrono::steady_clock::now();
    sent.observe("chat1", "第一句。今天去哪儿？", "", false, t0);
    sent.observe("chat1", "", "", false, t0 + std::chrono::seconds(1));
    CHECK(sent.generation_context(t0 + std::chrono::seconds(2)) == "今天去哪儿，");
    CHECK(sent.generation_context(t0 + std::chrono::seconds(700)).empty());
    sent.observe("chat2", "另一条", "", false, t0 + std::chrono::seconds(3));
    CHECK(sent.generation_context(t0 + std::chrono::seconds(4)).empty());
    sent.observe("chat2", "", "", true, t0 + std::chrono::seconds(5)); // ownDeletion must not count as sent
    CHECK(sent.generation_context(t0 + std::chrono::seconds(6)).empty());
    sent.observe("chat3", "Line 1\nSecond line", "", false, t0 + std::chrono::seconds(7));
    sent.observe("chat3", "", "", false, t0 + std::chrono::seconds(8));
    auto multiline = sent.generation_context(t0 + std::chrono::seconds(9));
    CHECK(!multiline.empty() && multiline.find("Second line") != std::string::npos);
}

static void test_stage4_features(const char *dict_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_stage4_feat_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    const fs::path local_dict = dir / "demo.vdict";
    fs::copy_file(dict_path, local_dict, fs::copy_options::overwrite_existing);
    {
        std::ofstream ff(dir / "PinyinFalseFriends.tsv");
        ff << "図書館\t图书馆\t本屋\tほんや\n";
    }
    const fs::path store_path = dir / "personal.vusr";
    {
        vime_store *raw = nullptr;
        CHECK(vime_store_open(store_path.c_str(), &raw) == VIME_OK);
        vime_user_event ev[] = {
            {1, VIME_JA, VIME_REGISTERED, "ほしねこ", "ほしねこ", "星猫", 1}
        };
        uint32_t applied = 0;
        CHECK(vime_store_apply(raw, ev, 1, &applied) == VIME_OK && applied == 1);
        vime_store_close(raw);
    }
    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open_with_store(local_dict.c_str(), dir.c_str(), store_path.c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, 0);
        CHECK(raw);
        std::string json = raw;
        CHECK(json.starts_with("{\"status\":0,"));
        return json;
    };
    send("startInput");
    send("privateInput", "", 0);
    send("setMode", "", 1, 0);
    send("configure", "", VIME_PREF_PINYIN_KANJI);
    send("setDate", "", 20260331);

    // DIFF-030: ima includes both HH:MM and H時M分; asu includes Reiwa date.
    auto ima = send("type", "ima");
    CHECK(contains(ima, ":") && contains(ima, "時") && contains(ima, "分"));
    send("clearComposition");
    auto asu = send("type", "asu");
    CHECK(contains(asu, "2026年4月1日") && contains(asu, "令和8年4月1日"));
    send("clearComposition");

    // DIFF-028: VIME_REGISTERED user word participates in multi-word Japanese sentence DP.
    auto reg_dp = send("type", "kyouhahoshineko");
    CHECK(contains(reg_dp, "\"text\":\"今日は星猫\"") || contains(reg_dp, "今日は星猫"));
    send("clearComposition");

    // DIFF-031: false-friend overlay commits with remaining keys when segmented.
    auto seg_ff = send("type", "tushuguanxyz");
    CHECK(contains(seg_ff, "\"text\":\"本屋\""));
    size_t idx = 0;
    size_t scan = seg_ff.find("\"candidates\":[");
    bool selected = false;
    while ((scan = seg_ff.find("{\"text\":", scan)) != std::string::npos) {
        if (seg_ff.compare(scan + 8, 8, "\"本屋\"") == 0) {
            auto res = send("select", "", int(idx));
            CHECK(contains(res, "\"insert\":\"本屋\"") && contains(res, "\"preedit\":\"xyz\""));
            selected = true;
            break;
        }
        ++idx;
        scan += 8;
    }
    CHECK(selected);
    fs::remove_all(dir);
}

static void test_stage5_features(const char *dict_path) {
    const fs::path dir = fs::temp_directory_path() /
                         ("vime_stage5_feat_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    const fs::path local_dict = dir / "demo.vdict";
    fs::copy_file(dict_path, local_dict, fs::copy_options::overwrite_existing);
    {
        auto bytes = vime::ExclusionList::encode_table({"を", "한글바이미", "정말"}, {});
        std::ofstream out(dir / "LearningExclusions.bin", std::ios::binary);
        out.write(reinterpret_cast<const char *>(bytes.data()), std::streamsize(bytes.size()));
    }
    {
        // One VKL1 bigram: 정말 -> 감사합니다.
        std::string word = "감사합니다";
        std::vector<uint8_t> bytes(64, 0);
        auto put = [&](size_t offset, uint64_t value, size_t width = 4) {
            for (size_t i = 0; i < width; ++i) bytes[offset + i] = uint8_t(value >> (8 * i));
        };
        put(0, 0x314c4b56); put(4, 1); put(8, 1); put(12, 1);
        put(16, 32); put(20, 48); put(24, 64); put(38, word.size(), 2);
        std::string previous = "정말";
        put(48, vime::ExclusionList::siphash24(reinterpret_cast<const uint8_t *>(previous.data()),
            previous.size(), 0x564B4C314B4F5230ULL, 0x9E3779B97F4A7C15ULL), 8);
        bytes.insert(bytes.end(), word.begin(), word.end());
        std::ofstream out(dir / "KoreanLexicon.bin", std::ios::binary);
        out.write(reinterpret_cast<const char *>(bytes.data()), std::streamsize(bytes.size()));
    }
    const fs::path store_path = dir / "personal.vusr";
    {
        vime_store *raw = nullptr;
        CHECK(vime_store_open(store_path.c_str(), &raw) == VIME_OK);
        vime_user_event ev[] = {
            {1, VIME_KOREAN, VIME_LEARNED, "한글바이미", "ㅎㅏㄴㄱㅡㄹㅂㅏㅇㅣㅁㅣ", "한글바이미", 5}
        };
        uint32_t applied = 0;
        CHECK(vime_store_apply(raw, ev, 1, &applied) == VIME_OK && applied == 1);
        vime_store_close(raw);
    }
    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open_with_store(local_dict.c_str(), dir.c_str(), store_path.c_str()), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0,
                    uint64_t rev = 0, int expect_status = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, rev);
        CHECK(raw);
        std::string json = raw;
        CHECK(json.starts_with("{\"status\":" + std::to_string(expect_status) + ","));
        return json;
    };
    auto revision = [](const std::string &frame) {
        constexpr std::string_view key = "\"revision\":";
        auto pos = frame.find(key);
        CHECK(pos != frame.npos);
        return std::stoull(frame.substr(pos + key.size()));
    };
    send("startInput");
    send("privateInput", "", 0);
    send("configure", "", VIME_PREF_REGION_CN | VIME_PREF_SUGGESTIONS);

    // Excluded next-word "を" filtered from suggestions & setSuggestions; "は" preserved;
    // revision=0 is rejected as VIME_STALE.
    send("setMode", "", 1, 0);
    send("type", "nihon");
    auto after_nihon = send("select", "", 0);
    CHECK(contains(after_nihon, "\"insert\":\"日本\"") && !contains(after_nihon, "\"text\":\"を\""));
    send("setSuggestions", "を\nは", 0, 0, 0, VIME_STALE);
    auto filtered_sug = send("setSuggestions", "を\nは", 0, 0, revision(after_nihon));
    CHECK(!contains(filtered_sug, "\"text\":\"を\"") && contains(filtered_sug, "\"text\":\"は\""));

    // Excluded anchor "정말" produces empty post-commit suggestions and suppresses learningRevision.
    send("setMode", "", 2, 0);
    send("type", "ㅈㅓㅇㅁㅏㄹ");
    auto ko_excl = send("space");
    CHECK(contains(ko_excl, "\"insert\":\"정말 \"") && contains(ko_excl, "\"candidates\":[]") &&
          !contains(ko_excl, "\"learningRevision\""));

    // Excluded OOV learned "한글바이미" is hidden on partial prefix "ㅎㅏㄴ" under REGION_CN,
    // while still typable when entered in full (and non-learning).
    auto ko_part = send("type", "ㅎㅏㄴ");
    CHECK(!contains(ko_part, "\"text\":\"한글바이미\""));
    send("clearComposition");
    auto ko_full = send("type", "ㅎㅏㄴㄱㅡㄹㅂㅏㅇㅣㅁㅣ");
    CHECK(contains(ko_full, "\"text\":\"한글바이미\""));
    auto ko_commit = send("space");
    CHECK(contains(ko_commit, "\"insert\":\"한글바이미 \"") && !contains(ko_commit, "\"learningRevision\""));

    // VIME_PREF_KOREAN_ONLY and Cheonjiin both suppress English mixed candidates.
    send("configure", "", VIME_PREF_KOREAN_ONLY);
    auto ko_only = send("type", "ㅗㄷㅣㅣㅐ");
    CHECK(!contains(ko_only, "\"text\":\"hello\""));
    send("clearComposition");
    send("configure", "", 0);
    send("setMode", "", 2, 1);
    send("cheonjiin", "ㅇ");
    send("cheonjiin", "ㅣ");
    send("cheonjiin", "ㆍ");
    auto cji = send("cheonjiin", "ㆍ");
    CHECK(!contains(cji, "\"text\":\"hello\"") && !contains(cji, "\"text\":\"world\""));
    send("clearComposition");

    // English direct-tap deleteSteps with platform document cluster tracking.
    send("setMode", "", 0, 0);
    send("toggleEnglish");
    CHECK(contains(send("type", "hel"), "\"insert\":\"hel\""));
    CHECK(contains(send("insertLiteral", "1"), "\"insert\":\"1\""));
    CHECK(contains(send("type", "world"), "\"insert\":\"world\""));
    vime::observe_document(host.get(), "doc1", "hel1world", "", false);
    vime::document_clusters(host.get(), {"h", "e", "l", "1", "w", "o", "r", "l", "d"});
    send("deleteStepsBegin");
    CHECK(contains(send("deleteStep", "", -2), "\"delete\":2"));
    CHECK(contains(send("deleteStep", "", 1), "\"insert\":\"l\""));
    send("toggleEnglish");

    fs::remove_all(dir);
}

int main(int argc, char **argv) {
    CHECK(argc == 2);
    test_templates();
    test_katakana_english();
    test_exclusions_unit();
    test_host_integration(argv[1]);
    test_stage4_features(argv[1]);
    test_stage5_features(argv[1]);
}
