#include "vime/vime.h"
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string>
#include <string_view>
#include <unistd.h>

namespace fs = std::filesystem;
using namespace std::string_view_literals;
#define CHECK(c) do { if (!(c)) { std::cerr << __LINE__ << ": " #c "\n"; std::exit(1); } } while (false)
static std::string bytes(const fs::path &path) {
    std::ifstream file(path, std::ios::binary);
    return std::string(std::istreambuf_iterator<char>(file), {});
}
static vime_candidate at(vime_session *s, uint32_t index = 0) {
    vime_candidate result;
    CHECK(vime_candidate_at(s, index, &result) == VIME_OK);
    return result;
}
static void type(vime_session *s, std::string_view text) {
    CHECK(vime_type(s, text.data(), text.size()) == VIME_OK);
}
static void segmented(vime_dictionary *dictionary, const fs::path &path) {
    vime_store *store;
    vime_session *s;
    CHECK(vime_store_open(path.c_str(), &store) == VIME_OK);
    CHECK(vime_session_create(dictionary, VIME_ZH, &s) == VIME_OK);
    CHECK(vime_session_set_store(s, store) == VIME_OK);
    CHECK(vime_set_options(s, VIME_HOLD_PREFIX) == VIME_OK);
    const char *commit;
    auto start = [&] {
        type(s, "nihao");
        CHECK(vime_set_caret(s, 2) == VIME_OK);
        auto prefix = at(s, 1);
        CHECK(prefix.text == "尼"sv);
        CHECK(vime_select(s, prefix.revision, 1, &commit) == VIME_OK && !*commit);
        CHECK(vime_acknowledge(s, prefix.revision, 11) == VIME_UNSUPPORTED);
        CHECK(vime_preedit(s) == "尼hao"sv);
    };
    auto finish = [&] {
        auto last = at(s);
        CHECK(last.text == "好"sv);
        CHECK(vime_select(s, last.revision, 0, &commit) == VIME_OK && commit == "尼好"sv);
        return last.revision;
    };
    start();
    CHECK(!fs::exists(path));
    CHECK(vime_backspace(s) == VIME_OK);
    type(s, "o");
    auto revision = finish();
    CHECK(!fs::exists(path));
    CHECK(vime_acknowledge(s, revision, 12) == VIME_OK);
    CHECK(vime_acknowledge(s, revision, 13) == VIME_STALE);
    CHECK(bytes(path).find("尼好") != std::string::npos);
    CHECK(vime_restore(s, revision, "尼好") == VIME_OK);
    CHECK(bytes(path).find("尼好") == std::string::npos);
    CHECK(vime_preedit(s) == "尼hao"sv);
    revision = finish();
    CHECK(vime_acknowledge(s, revision, 14) == VIME_OK);
    type(s, "nihao");
    CHECK(at(s).text == "尼好"sv && at(s).reading == "ni hao"sv);
    vime_reset(s);
    start();
    CHECK(vime_session_set_store(s, nullptr) == VIME_OK);
    CHECK(vime_session_set_store(s, store) == VIME_OK);
    CHECK(vime_acknowledge(s, finish(), 15) == VIME_UNSUPPORTED);
    vime_session_destroy(s);
    vime_store_close(store);
}

int main(int argc, char **argv) {
    CHECK(argc == 2);
    char dir[] = "personal.XXXXXX";
    CHECK(mkdtemp(dir));
    auto path = fs::path(dir) / "user.vime";
    vime_dictionary *dictionary;
    CHECK(vime_dictionary_map(argv[1], &dictionary) == VIME_OK);
    {
        auto segmented_dir = fs::path(dir) / "segmented";
        fs::create_directory(segmented_dir);
        segmented(dictionary, segmented_dir / "words.vusr");
        fs::remove_all(segmented_dir);
    }
    vime_session *s;
    CHECK(vime_session_create(dictionary, VIME_ZH, &s) == VIME_OK);
    vime_store *store;
    CHECK(vime_store_open(path.c_str(), &store) == VIME_OK);
    const char *commit;
    type(s, "ni");
    auto item = at(s, 1);
    CHECK(item.text == "尼"sv);
    CHECK(vime_select(s, item.revision, item.index, &commit) == VIME_OK);
    CHECK(vime_acknowledge(s, item.revision, 100) == VIME_UNSUPPORTED);
    CHECK(fs::is_empty(dir));
    CHECK(vime_session_set_store(s, store) == VIME_OK);
    type(s, "ni");
    CHECK(at(s).text == "你"sv);
    item = at(s, 1);
    CHECK(vime_select(s, item.revision, item.index, &commit) == VIME_OK);
    CHECK(fs::is_empty(dir));
    CHECK(vime_acknowledge(s, item.revision + 1, 101) == VIME_STALE);
    CHECK(vime_acknowledge(s, item.revision, 101) == VIME_OK);
    CHECK(vime_acknowledge(s, item.revision, 102) == VIME_STALE);
    CHECK(bytes(path).find("尼") != std::string::npos);
    CHECK(vime_restore(s, item.revision, "尼") == VIME_OK);
    CHECK(bytes(path).find("尼") == std::string::npos);
    item = at(s, 1);
    CHECK(vime_select(s, item.revision, item.index, &commit) == VIME_OK);
    CHECK(vime_acknowledge(s, item.revision, 102) == VIME_OK);
    vime_store_close(store);
    type(s, "ni");
    CHECK(at(s).text == "尼"sv);
    type(s, "hao");
    CHECK(vime_set_caret(s, 2) == VIME_OK && at(s).text == "你"sv);
    CHECK(vime_set_caret(s, 5) == VIME_OK && at(s).text == "你好"sv);
    vime_reset(s);
    type(s, "ni");
    CHECK(at(s).text == "尼"sv);
    CHECK(vime_store_open(path.c_str(), &store) == VIME_OK);
    auto prior = bytes(path);
    CHECK(vime_session_set_store(s, nullptr) == VIME_OK);
    CHECK(at(s).text == "你"sv);
    item = at(s);
    CHECK(vime_select(s, item.revision, item.index, &commit) == VIME_OK);
    CHECK(vime_acknowledge(s, item.revision, 103) == VIME_UNSUPPORTED);
    CHECK(bytes(path) == prior);

    vime_user_event events[] = {
        {201, VIME_ZH, VIME_REGISTERED, "hang", "hang", "行", 1},
        {202, VIME_ZH, VIME_REGISTERED, "xing", "xing", "行", 1},
        {203, VIME_ZH, VIME_REGISTERED, "hang", "hang", "行", -1},
        {204, VIME_JA, VIME_SHORTCUT, "かな", "かな", "カナ記号", 1},
        {205, VIME_JA, VIME_REGISTERED, "かな", "かな", "仮名文字", 1},
        {206, VIME_ZH, VIME_LEARNED, "ni", "ni", "尼", 3},
        {207, VIME_ZH, VIME_LEARNED, "xx", "xx", "bad\ntext", 1}
    };
    uint32_t applied;
    CHECK(vime_store_apply(store, events, 7, &applied) == VIME_INVALID_INPUT && applied == 0);
    CHECK(bytes(path) == prior);
    CHECK(vime_store_apply(store, events, 6, &applied) == VIME_OK && applied == 6);
    prior = bytes(path);
    CHECK(vime_store_apply(store, events, 6, &applied) == VIME_OK && !applied && bytes(path) == prior);
    CHECK(vime_session_set_store(s, store) == VIME_OK);
    type(s, "hang");
    CHECK(!vime_candidate_count(s));
    vime_reset(s);
    type(s, "xing");
    CHECK(at(s).text == "行"sv);
    vime_reset(s);
    type(s, "ni");
    CHECK(at(s).text == "尼"sv);
    CHECK(vime_store_clear_learning(store, 300) == VIME_OK);
    CHECK(at(s).text == "尼"sv); // already presented candidates remain frozen
    vime_reset(s);
    CHECK(vime_store_apply(store, events, 6, &applied) == VIME_OK && !applied);
    type(s, "ni");
    CHECK(at(s).text == "你"sv);
    vime_session_destroy(s);
    CHECK(vime_session_create(dictionary, VIME_ROMAJI, &s) == VIME_OK);
    CHECK(vime_session_set_store(s, store) == VIME_OK);
    type(s, "kana");
    CHECK(at(s).text == "カナ記号"sv || at(s, 1).text == "カナ記号"sv);
    type(s, "henkan");
    CHECK(vime_set_range(s, 4) == VIME_OK);
    CHECK(at(s).text == "仮名文字"sv);
    for (uint32_t i = 0; i < vime_candidate_count(s); ++i) CHECK(at(s, i).text != "カナ記号"sv);
    vime_session_destroy(s);
    CHECK(vime_session_create(dictionary, VIME_SHUANGPIN, &s) == VIME_OK);
    CHECK(vime_session_set_store(s, store) == VIME_OK);
    CHECK(vime_set_shuangpin(s, "flypy") == VIME_OK);
    type(s, "nihc");
    item = at(s);
    CHECK(vime_select(s, item.revision, item.index, &commit) == VIME_OK);
    CHECK(vime_acknowledge(s, item.revision, 400) == VIME_OK);
    type(s, "nihc");
    CHECK(vime_candidate_flags(s, at(s).revision, 0) & VIME_LEARNED);
    vime_reset(s);
    CHECK(vime_set_shuangpin(s, "mspy") == VIME_OK);
    type(s, "nihc");
    for (uint32_t i = 0; i < vime_candidate_count(s); ++i) CHECK(at(s, i).text != "你好"sv);
    vime_session_destroy(s);
    vime_dictionary_close(dictionary);
    vime_store_close(store);
    std::ofstream(path, std::ios::app) << 'x';
    CHECK(vime_store_open(path.c_str(), &store) == VIME_CORRUPT_STORE && !store);
    fs::remove_all(dir);
}
