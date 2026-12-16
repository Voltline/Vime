#include "plist.hpp"
#include "backup_keys.hpp"
#include "registry.hpp"
#include <iostream>
#include <cstdlib>

#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)
using namespace vime;

int main(int argc, char **argv) {
    CHECK(argc == 2);
    vime_dictionary *dict = nullptr;
    CHECK(vime_dictionary_map(argv[1], &dict) == VIME_OK);
    Personal store("");
    CHECK(store.edit([](PersonalWords &rows) {
        rows[{VIME_ZH, "nihao", "ni hao", "你好", VIME_REGISTERED}] = {1, 0};
        rows[{VIME_ZH, "nh", "ni hao", "你好", VIME_REGISTERED}] = {1, 0};
        rows[{VIME_JA, "かな", "カナ", "仮名", VIME_LEARNED}] = {2, 0};
        rows[{VIME_KOREAN, "한국", "ㅎㅏㄴㄱㅜㄱ", "한국", VIME_LEARNED}] = {4, 0};
        return VIME_OK;
    }) == VIME_OK);
    auto run = [&](std::string op, std::string lang, std::string data = {}) {
        return LearnedRequest{op, lang, "", "", data}.run(store, dict);
    };
    auto incoming = base64("你好\tNI’hao\t22\n错\t123\t3\n");
    CHECK(run("import", "zh", incoming) == "{\"added\":1,\"skipped\":1}");
    CHECK(run("import", "zh", incoming) == "{\"added\":0,\"skipped\":2}");
    CHECK(run("list", "zh").find("\"count\":22") != std::string::npos);
    CHECK(run("list", "ja").find("\"reading\":\"カナ\"") != std::string::npos);
    CHECK(run("export", "ja").find(base64("仮名\tかな\t2\n")) != std::string::npos);
    {
        Personal ja_space("");
        CHECK(ja_space.edit([](PersonalWords &rows) {
            rows[{VIME_JA, "かなへんかん", "かなへんかん", "仮名変換", VIME_LEARNED}] = {3, 0};
            return VIME_OK;
        }) == VIME_OK);
        CHECK((LearnedRequest{"list", "ja", "", "", ""}.run(ja_space, dict)).find("\"reading\":\"カナヘンカン\"") != std::string::npos);
        CHECK((LearnedRequest{"forget", "ja", "仮名変換", "かな へんかん", ""}.run(ja_space, dict)) == "{\"ok\":true}");
        CHECK(ja_space.words().empty());
    }
    CHECK(run("export", "ko").find(base64("한국\t4\n")) != std::string::npos);
    CHECK(run("summary", "all").starts_with("{\"dictionary\":1,\"learned\":3,"));
    CHECK(run("clear", "ja") == "{\"ok\":true}");
    CHECK(run("list", "ja") == "{\"entries\":[]}");
    CHECK(run("list", "ko").find("한국") != std::string::npos);
    CHECK(run("clear", "all") == "{\"ok\":true}");
    CHECK(store.words().size() == 2);
    CHECK(store.edit([](PersonalWords &rows) {
        rows.clear();
        return VIME_STALE;
    }) == VIME_STALE);
    CHECK(store.words().size() == 2);
    for (auto raw : {"a", "ab", "abc", "你好", "رمز"}) CHECK(unbase64(base64(raw), 12) == raw);
    {
        ExchangeFile android_legacy("/tmp/app/cache/vime", "/tmp/app/cache/import-user.txt", "import-");
        ExchangeFile android_native("/tmp/app/cache/vime-native/", "/tmp/app/cache/export-zh.txt", "export-");
        CHECK(android_legacy.path == "/tmp/app/cache/import-user.txt");
        CHECK(android_native.path == "/tmp/app/cache/export-zh.txt");
        bool rejected_bad_prefix = false;
        try { ExchangeFile("/tmp/app/cache/vime-native", "/tmp/other/export-zh.txt", "export-"); }
        catch (decltype(VIME_INVALID_ARGUMENT) st) { rejected_bad_prefix = (st == VIME_INVALID_ARGUMENT); }
        CHECK(rejected_bad_prefix);
    }
    Registry zh{dict, false}, ja{dict, true};
    zh.parse_lines("你好\tnihao\n错误\t123\n");
    CHECK(zh.skipped == 1 && zh.entries.size() == 1);
    CHECK(zh.serialize(false) == "你好\tni hao\n");
    ja.parse_lines("!header\nかな\t仮名\t短縮よみ\nか\t字\t抑制単語\n");
    CHECK(ja.skipped == 1 && ja.entries.size() == 1);
    CHECK(ja.serialize().find("\"reading\":\"カナ\"") != std::string::npos);
    CHECK(store.edit([&](PersonalWords &rows) {
        CHECK(zh.apply(rows, true) == 0);
        CHECK(ja.apply(rows, true) == 1);
        return VIME_OK;
    }) == VIME_OK);
    CHECK(store.words().size() == 3);
    CHECK(decode_document(std::string("\xff\xfe\x3d\xd8\x00\xde", 6)) == "😀");
    CHECK(decode_document(std::string("\xfe\xff\x30\x4b", 4)) == "か");
    std::string scel(0x2628, '\0');
    auto put16 = [&](size_t pos, unsigned value) { scel[pos] = char(value); scel[pos+1] = char(value >> 8); };
    put16(0, 0x1540);
    put16(0x130, U'词');
    put16(0x1540, 1);
    put16(0x1544, 42);
    put16(0x1546, 4);
    put16(0x1548, 'n');
    put16(0x154a, 'i');
    for (unsigned value : {1u, 2u, 42u, 2u, unsigned(U'你'), 0u}) {
        scel.resize(scel.size()+2);
        put16(scel.size()-2, value);
    }
    CHECK(CellDictionary{scel}.merge(store, dict).find("\"added\":1") != std::string::npos);
    CHECK(store.words().size() == 4);
    scel.pop_back();
    try { CellDictionary{scel}.merge(store, dict); CHECK(false); }
    catch (decltype(VIME_INVALID_INPUT) status) { CHECK(status == VIME_INVALID_INPUT); }
    CHECK(store.words().size() == 4);
    {
        auto blocked = ExclusionList::encode_table({"尼好"}, {});
        ExclusionList exclusions;
        CHECK(exclusions.load_bytes(blocked.data(), blocked.size()));
        Personal filtered("");
        const auto imp = LearnedRequest{"import", "zh", "", "", base64("尼好\tni hao\t5\n好你\thao ni\t5\n")}
                             .run(filtered, dict, false, false, &exclusions);
        CHECK(imp == "{\"added\":1,\"skipped\":1}");
        CHECK(filtered.words().size() == 1);
        std::string scel2(0x2628, '\0');
        auto p16 = [&](size_t pos, unsigned value) { scel2[pos] = char(value); scel2[pos + 1] = char(value >> 8); };
        p16(0, 0x1540);
        p16(0x130, U'词');
        p16(0x1540, 2);
        p16(0x1544, 1); p16(0x1546, 4); p16(0x1548, 'n'); p16(0x154a, 'i');
        p16(0x154c, 2); p16(0x154e, 6); p16(0x1550, 'h'); p16(0x1552, 'a'); p16(0x1554, 'o');
        for (unsigned v : {1u, 4u, 1u, 2u, 4u, unsigned(U'你'), unsigned(U'好'), 0u,
                           1u, 4u, 1u, 2u, 4u, unsigned(U'尼'), unsigned(U'好'), 0u}) {
            scel2.resize(scel2.size() + 2);
            p16(scel2.size() - 2, v);
        }
        const auto mrg = CellDictionary{scel2}.merge(filtered, dict, &exclusions);
        CHECK(mrg == "{\"name\":\"词\",\"added\":1,\"skipped\":1}");
        CHECK(filtered.words().size() == 2);
    }
    using V = plist::Value;
    V object{V::Map{
        {"vime.sound", V{true}}, {"offset", V{int64_t(-199)}}, {"vime.heightFactor", V{1.07}},
        {"items", V{V::Array{V{std::string("😀")}, V{std::string("日本語")}}}},
        {"vime.keyLayout", V{plist::Data{"{}"}}}
    }};
    auto bytes = plist::Writer().encode(object);
    auto parsed = plist::Reader(bytes).parse();
    CHECK(plist::Writer().encode(parsed) == bytes);
    auto &map = parsed.as<V::Map>();
    CHECK(map.at("vime.keyLayout").as<plist::Data>().bytes == "{}");
    CHECK(map.at("items").as<V::Array>()[0].as<std::string>() == "😀");
    CHECK(map.at("offset").as<int64_t>() == -199);
    CHECK(portable_setting("vime.heightFactor") && !portable_setting("vime.customSkinID"));
    CHECK(portable_setting("vime.toolbarItems") && portable_setting("vime.brandGearBadge"));
    CHECK(portable_setting("vime.deleteSwipeSwapped") && portable_setting("vime.taiwanTraditional"));
    CHECK(!portable_setting("vime.clipboardSuggestions") && !portable_setting("vime.skinRevision"));
    auto rejected = [](std::string_view raw) {
        try { plist::Reader(raw).parse(); return false; }
        catch (decltype(VIME_INVALID_INPUT)) { return true; }
    };
    CHECK(rejected(bytes.substr(0, bytes.size()-1)));
    auto loop = plist::Writer().encode(V{V::Array{V{true}}});
    loop[13] = 0; // Root array points to itself.
    CHECK(rejected(loop));
    bytes.back() = char(0xff);
    bytes[bytes.size()-8] = char(0xff);
    {
        Personal ordered("");
        Registry reg{dict, false};
        reg.parse_lines("你\tni\n好\thao\n");
        CHECK(reg.entries.size() == 2);
        CHECK(ordered.edit([&](PersonalWords &rows) {
            reg.apply(rows, false);
            return VIME_OK;
        }) == VIME_OK);
        Registry loaded{dict, false};
        loaded.collect(ordered.words());
        CHECK(loaded.serialize(false) == "你\tni\n好\thao\n");
    }
    // B-28 / B-29 / P2-004a: UTF-16LE BOM import, c=N / c=0 / swapped columns, and separate kind count.
    {
        Personal p("");
        std::string utf16_tsv("\xff\xfe", 2);
        std::u16string body = u"ni hao\t\u4f60\u597d\tc=3\n\u9519\tni\t0\n";
        for (char16_t ch : body) {
            utf16_tsv.push_back(char(ch & 0xff));
            utf16_tsv.push_back(char(ch >> 8));
        }
        const auto imp_res = LearnedRequest{"import", "zh", "", "", base64(utf16_tsv)}.run(p, dict);
        CHECK(imp_res == "{\"added\":1,\"skipped\":1}");
        CHECK(p.edit([](PersonalWords &rows) {
            rows[{VIME_JA, "かな", "かな", "仮名", VIME_REGISTERED}] = {1, 0};
            rows[{VIME_JA, "かな", "かな", "仮名", VIME_SHORTCUT}] = {1, 0};
            return VIME_OK;
        }) == VIME_OK);
        const auto sum_res = LearnedRequest{"summary", "all", "", "", ""}.run(p, dict);
        CHECK(sum_res.starts_with("{\"dictionary\":2,\"learned\":1,"));
    }
    CHECK(rejected(bytes));
    vime_dictionary_close(dict);
}
