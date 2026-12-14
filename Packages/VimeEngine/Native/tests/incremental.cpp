#include "dictionary.hpp"
#include "japanese.hpp"
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <sstream>

using Session = std::unique_ptr<vime_session, decltype(&vime_session_destroy)>;
static size_t checks;
static std::string context;
#define CHECK(x) do { if (!(x)) { std::cerr << context << " line " << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)

static Session start(vime_dictionary *dictionary, uint32_t layout, uint32_t flags) {
    vime_session *raw = nullptr;
    CHECK(vime_session_create(dictionary, layout, &raw) == VIME_OK);
    Session result(raw, vime_session_destroy);
    if (flags) CHECK(vime_set_options(raw, flags) == VIME_OK);
    return result;
}

static std::vector<std::string> syllables(vime_session *s) {
    std::vector<std::string> out;
    CHECK(vime_syllables(s, [](void *ctx, const char *, const char *reading, uint32_t) {
        static_cast<std::vector<std::string> *>(ctx)->emplace_back(reading);
    }, &out) == VIME_OK);
    return out;
}

static void compare(vime_session *a, vime_session *b) {
    ++checks;
    auto as_text = [](const char *s) { return std::string_view(s ? s : ""); };
    CHECK(as_text(vime_preedit(a)) == vime_preedit(b));
    CHECK(as_text(vime_live_preedit(a)) == vime_live_preedit(b));
    CHECK(vime_caret(a) == vime_caret(b));
    CHECK(as_text(vime_chinese_keys(a)) == as_text(vime_chinese_keys(b)));
    CHECK(as_text(vime_direct_prefix(a)) == as_text(vime_direct_prefix(b)));
    CHECK(syllables(a) == syllables(b));
    const auto count = vime_candidate_count(a);
    CHECK(count == vime_candidate_count(b));
    for (uint32_t i = 0; i < count; ++i) {
        vime_candidate x{}, y{};
        CHECK(vime_candidate_at(a, i, &x) == VIME_OK && vime_candidate_at(b, i, &y) == VIME_OK);
        CHECK(x.index == i && y.index == i && x.consumed == y.consumed && x.cost == y.cost);
        CHECK(as_text(x.text) == y.text && as_text(x.reading) == y.reading);
        CHECK(vime_candidate_flags(a, x.revision, i) == vime_candidate_flags(b, y.revision, i));
    }
}

static void exercise(vime_dictionary *d, uint32_t layout, std::string_view input, uint32_t flags = 0) {
    auto live = start(d, layout, flags);
    std::u32string keys;
    CHECK(vime::decode(input, keys) && !keys.empty());
    std::string typed, document;
    const auto verify = [&] {
        auto fresh = start(d, layout, flags);
        if (!typed.empty()) CHECK(vime_type(fresh.get(), typed.data(), typed.size()) == VIME_OK);
        if (layout == VIME_ENGLISH) {
            vime_edit edit{};
            CHECK(vime_take_edit(live.get(), &edit) == VIME_OK && document.ends_with(edit.replace_before));
            document.resize(document.size() - std::string_view(edit.replace_before).size());
            document += edit.insert;
            CHECK(document == typed);
        }
        compare(live.get(), fresh.get());
    };
    for (const auto c : keys) {
        const auto key = vime::encode({&c, 1});
        typed += key;
        context = std::string(input) + " + " + typed;
        CHECK(vime_type(live.get(), key.data(), key.size()) == VIME_OK);
        verify();
    }
    // A repeated Cheonjiin consonant cycles through one removable stroke.
    // Two-set deletion keeps the previous committed syllable intact.
    // Compare these with replaying the original input and editing it anew.
    const bool korean = layout == VIME_KOREAN || layout == VIME_CHEONJIIN;
    for (size_t erased = 0; !typed.empty(); ++erased) {
        context = std::string(input) + " backspace " + std::to_string(erased + 1);
        CHECK(vime_backspace(live.get()) == VIME_OK);
        if (korean) {
            auto fresh = start(d, layout, flags);
            CHECK(vime_type(fresh.get(), input.data(), input.size()) == VIME_OK);
            for (size_t i = 0; i <= erased; ++i) CHECK(vime_backspace(fresh.get()) == VIME_OK);
            compare(live.get(), fresh.get());
            if (!*vime_preedit(live.get())) break;
            CHECK(erased < keys.size() * 2);
        } else {
            if (layout == VIME_ROMAJI) {
                // Romaji deletes the last kana shown, not the last key.
                vime::KanaInput shown;
                shown.keys = keys;
                CHECK(vime::transcribe(shown, true));
                keys = vime::backspace_keys(shown, true);
            } else keys.pop_back();
            typed = vime::encode(keys);
            verify();
        }
    }
    CHECK(vime_backspace(live.get()) == VIME_OUT_OF_RANGE);
    vime_reset(live.get());
    compare(live.get(), start(d, layout, flags).get());
}

static void transaction(vime_dictionary *pack, uint32_t language, std::string_view input, std::string_view target) {
    context = "select / restore / reconvert " + std::string(input);
    auto live = start(pack, language, 0), fresh = start(pack, language, 0);
    CHECK(vime_type(live.get(), input.data(), input.size()) == VIME_OK);
    CHECK(vime_type(fresh.get(), input.data(), input.size()) == VIME_OK);
    auto select = [&] {
        for (uint32_t i = 0; i < vime_candidate_count(live.get()); ++i) {
            vime_candidate item{};
            CHECK(vime_candidate_at(live.get(), i, &item) == VIME_OK);
            if (item.text != target) continue;
            const char *commit = nullptr;
            CHECK(vime_select(live.get(), item.revision, i, &commit) == VIME_OK);
            CHECK(commit && target == commit && !*vime_preedit(live.get()));
            return item.revision;
        }
        return uint64_t{};
    };
    auto first = select();
    std::string surface(target);
    CHECK(first && vime_restore(live.get(), first, surface.c_str()) == VIME_OK);
    compare(live.get(), fresh.get());
    CHECK(select());
    CHECK(vime_reconvert(live.get(), surface.c_str()) == VIME_OK);
    CHECK(select());
}

int main(int argc, char **argv) {
    CHECK(argc == 3);
    vime_dictionary *pack = nullptr;
    CHECK(vime_dictionary_map(argv[1], &pack) == VIME_OK);
    std::ifstream corpus(argv[2]);
    size_t samples = 0;
    for (std::string row; std::getline(corpus, row); ) {
        std::istringstream in(row);
        std::string name, group, input, target;
        CHECK(in >> name >> group >> input >> target);
        if (name == "fullPinyin") name = "zh";
        if (name == "kana") name = "ja";
        uint32_t layout = 0;
        for (uint32_t i = 1; i < std::size(vime::language_names); ++i)
            if (name == vime::language_names[i]) layout = i;
        CHECK(layout);
        exercise(pack, layout, input);
        if (layout == VIME_NINE_KEY || layout == VIME_SHUANGPIN || layout == VIME_JYUTPING)
            exercise(pack, layout, input, VIME_DISPLAY_READING);
        ++samples;
    }
    CHECK(corpus.eof() && samples);
    exercise(pack, VIME_ZH, "xi'anren");
    exercise(pack, VIME_ZH, "nihaoshijie", VIME_FUZZY | VIME_SPELLING | VIME_INITIALS);
    for (auto mixed : {"nhao", "ni'h", "nihaom", "mingtianzaoshangj", "kafeid"})
        exercise(pack, VIME_ZH, mixed, VIME_INITIALS | VIME_MIXED_ENGLISH);
    std::string numbers;
    while (numbers.size() < 125) numbers += "64426";
    exercise(pack, VIME_NINE_KEY, numbers + "644");
    transaction(pack, VIME_ZH, "nihao", "你好");
    transaction(pack, VIME_NINE_KEY, "64426", "你好");
    transaction(pack, VIME_SHUANGPIN, "nihc", "你好");
    transaction(pack, VIME_BOPOMOFO, "ㄋㄧˇㄏㄠˇ", "你好");
    transaction(pack, VIME_JYUTPING, "nei5hou2", "你好");
    transaction(pack, VIME_CANGJIE, "onf", "你");
    transaction(pack, VIME_QUICK, "of", "你");
    transaction(pack, VIME_WUBI, "wqi", "你");
    exercise(pack, VIME_JYUTPING, "neixxhou2", VIME_DISPLAY_READING);
    exercise(pack, VIME_BOPOMOFO, "ㄋㄧˇㄏㄠˇ");
    exercise(pack, VIME_ROMAJI, "gakkouniikimasu");
    exercise(pack, VIME_KOREAN, "ㅎㅏㄴㄱㅡㄹ");
    exercise(pack, VIME_KOREAN, "ㄱㅏㄴㅏ");
    exercise(pack, VIME_CHEONJIIN, "ㅅㅅㅣㆍㄴㄱㅡㄴㄴ");
    exercise(pack, VIME_ENGLISH, "keyboard");
    exercise(pack, VIME_ENGLISH, "don't");
    vime_dictionary_close(pack);
    std::cout << samples << " corpus rows, " << checks << " incremental comparisons\n";
}
