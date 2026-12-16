#include "vime/vime.h"
#include <chrono>
#include <cstdlib>
#include <iostream>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

using namespace std::string_view_literals;
#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (0)

static vime_candidate at(vime_session *s, uint32_t index = 0) {
    vime_candidate item{};
    CHECK(vime_candidate_at(s, index, &item) == VIME_OK);
    return item;
}

static void ranking(vime_dictionary *d) {
    vime_session *s;
    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    vime_rank_batch batch{};
    const int32_t costs[] = {8, -1};
    CHECK(vime_type(s, "nihao", 5) == VIME_OK);
    auto count = vime_candidate_count(s);
    const auto old = at(s);
    CHECK(vime_rank_begin(s, 8, 1000000, &batch) == VIME_OK);
    CHECK(batch.count >= 2 && batch.consumed == 5 && batch.revision == old.revision);
    const std::string second = at(s, 1).text;
    const auto prefix = at(s, batch.count);
    CHECK(prefix.consumed < batch.consumed);
    const std::string prefix_text = prefix.text;
    std::vector<int32_t> scores(batch.count);
    scores[0] = INT32_MAX;
    scores[1] = INT32_MIN;
    CHECK(vime_rank_finish(s, batch.revision, scores.data(), 1) == VIME_INVALID_ARGUMENT);
    CHECK(vime_rank_finish(s, batch.revision, scores.data(), batch.count) == VIME_OK);
    CHECK(at(s).text == second && at(s).cost == 0 && vime_candidate_count(s) == count);
    CHECK(at(s, batch.count).consumed == prefix.consumed && at(s, batch.count).text == prefix_text);
    const char *commit;
    CHECK(vime_select(s, old.revision, 0, &commit) == VIME_STALE);
    CHECK(vime_rank_finish(s, batch.revision, scores.data(), batch.count) == VIME_STALE);
    CHECK(vime_set_caret(s, 2) == VIME_OK && at(s).text == "你"sv);
    CHECK(vime_rank_begin(s, 8, 10000, &batch) == VIME_UNSUPPORTED);
    CHECK(vime_set_caret(s, 5) == VIME_OK);
    CHECK(vime_rank_begin(s, 2, 1000000, &batch) == VIME_OK);
    CHECK(vime_backspace(s) == VIME_OK);
    CHECK(vime_rank_finish(s, batch.revision, costs, 2) == VIME_STALE);
    vime_reset(s);
    CHECK(vime_type(s, "ni", 2) == VIME_OK);
    CHECK(vime_rank_begin(s, 2, 1, &batch) == VIME_OK);
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
    CHECK(vime_rank_finish(s, batch.revision, costs, 2) == VIME_STALE);
    CHECK(at(s).text == "你"sv);
    for (auto freeze : {vime_rank_freeze, vime_trim}) {
        vime_reset(s);
        CHECK(vime_type(s, "ni", 2) == VIME_OK);
        CHECK(vime_rank_begin(s, 2, 1000000, &batch) == VIME_OK);
        freeze(s);
        CHECK(vime_rank_finish(s, batch.revision, costs, 2) == VIME_STALE);
        CHECK(vime_select(s, batch.revision, 0, &commit) == VIME_OK && commit == "你"sv);
        vime_trim(s);
        CHECK(vime_restore(s, batch.revision, commit) == VIME_OK);
        CHECK(vime_preedit(s) == "ni"sv && vime_caret(s) == 2);
    }
    vime_session_destroy(s);

    // Calendar candidates must retain their pre-rerank slots even under heavy
    // LM penalties so dates are never buried below single-character fallbacks.
    CHECK(vime_session_create(d, VIME_ROMAJI, &s) == VIME_OK);
    CHECK(vime_set_date(s, 20240229) == VIME_OK);
    CHECK(vime_type(s, "ashita", 6) == VIME_OK);
    std::vector<uint32_t> cal_slots;
    std::vector<std::string> cal_texts;
    const auto ja_count = vime_candidate_count(s);
    for (uint32_t i = 0; i < ja_count; ++i) {
        const auto item = at(s, i);
        if (vime_candidate_flags(s, item.revision, i) & VIME_CALENDAR) {
            cal_slots.push_back(i);
            cal_texts.emplace_back(item.text);
        }
    }
    CHECK(cal_slots.size() >= 2 && cal_texts[0] == "2024年3月1日" && cal_texts[1] == "2024/03/01");
    CHECK(vime_rank_begin(s, 8, 1000000, &batch) == VIME_OK);
    std::vector<int32_t> ja_scores(batch.count, 0);
    for (uint32_t slot : cal_slots)
        if (slot < batch.count) ja_scores[slot] = INT32_MAX;
    CHECK(vime_rank_finish(s, batch.revision, ja_scores.data(), batch.count) == VIME_OK);
    for (size_t k = 0; k < cal_slots.size(); ++k) {
        if (cal_slots[k] >= batch.count) continue;
        CHECK(at(s, cal_slots[k]).text == cal_texts[k]);
    }
    vime_session_destroy(s);

    // DIFF-067: learned Chinese phrases and mixed-English candidates remain pinned during vime_rank_finish.
    {
        vime_store *store = nullptr;
        CHECK(vime_store_open(nullptr, &store) == VIME_OK);
        CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
        CHECK(vime_session_set_store(s, store) == VIME_OK);
        CHECK(vime_type(s, "nihao", 5) == VIME_OK);
        const auto pick = at(s, 0);
        CHECK(std::string_view(pick.text) == "你好");
        CHECK(vime_select(s, pick.revision, 0, &commit) == VIME_OK);
        CHECK(vime_acknowledge(s, pick.revision, 1) == VIME_OK);
        vime_reset(s);
        CHECK(vime_type(s, "nihao", 5) == VIME_OK);
        CHECK(vime_candidate_flags(s, at(s, 0).revision, 0) & VIME_LEARNED);
        CHECK(vime_rank_begin(s, 8, 1000000, &batch) == VIME_OK);
        std::vector<int32_t> zh_scores(batch.count, INT32_MIN);
        zh_scores[0] = INT32_MAX;
        CHECK(vime_rank_finish(s, batch.revision, zh_scores.data(), batch.count) == VIME_OK);
        CHECK(std::string_view(at(s, 0).text) == "你好");

        vime_reset(s);
        CHECK(vime_set_options(s, VIME_MIXED_ENGLISH) == VIME_OK);
        CHECK(vime_type(s, "nihaoVime", 9) == VIME_OK);
        const auto mix0 = at(s, 0);
        const std::string mix0_text(mix0.text);
        CHECK(vime_candidate_flags(s, mix0.revision, 0) & VIME_MIXED_ENGLISH);
        CHECK(vime_rank_begin(s, 8, 1000000, &batch) == VIME_OK);
        std::vector<int32_t> mix_scores(batch.count, INT32_MIN);
        mix_scores[0] = INT32_MAX;
        CHECK(vime_rank_finish(s, batch.revision, mix_scores.data(), batch.count) == VIME_OK);
        CHECK(std::string_view(at(s, 0).text) == mix0_text);

        vime_session_set_store(s, nullptr);
        vime_session_destroy(s);
        vime_store_close(store);
    }
}

// The same immutable dictionary backs four languages. On every step compare
// live incremental state against a fresh session given the entire prefix.
static void equivalent(vime_session *a, vime_session *b) {
    CHECK(std::string_view(vime_preedit(a)) == vime_preedit(b));
    CHECK(std::string_view(vime_live_preedit(a)) == vime_live_preedit(b));
    CHECK(vime_caret(a) == vime_caret(b));
    const auto count = vime_candidate_count(a);
    CHECK(count == vime_candidate_count(b));
    for (uint32_t i = 0; i < count; ++i) {
        auto x = at(a, i), y = at(b, i);
        CHECK(std::string_view(x.text) == y.text && std::string_view(x.reading) == y.reading);
        CHECK(x.consumed == y.consumed && x.cost == y.cost);
        CHECK(vime_candidate_flags(a, x.revision, i) == vime_candidate_flags(b, y.revision, i));
    }
}

static void compare(vime_dictionary *d, uint32_t language, std::string_view input) {
    vime_session *s;
    CHECK(vime_session_create(d, language, &s) == VIME_OK);
    std::vector<size_t> ends{0};
    auto check = [&] {
        vime_session *fresh;
        CHECK(vime_session_create(d, language, &fresh) == VIME_OK);
        if (ends.back()) CHECK(vime_type(fresh, input.data(), ends.back()) == VIME_OK);
        vime_trim(s);
        if (std::string_view(vime_preedit(s)) != vime_preedit(fresh))
            std::cerr << language << " at " << ends.back() << " live " << vime_preedit(s)
                      << " fresh " << vime_preedit(fresh) << '\n';
        equivalent(s, fresh);
        vime_session_destroy(fresh);
    };
    while (ends.back() < input.size()) {
        size_t start = ends.back(), end = start + 1;
        while (end < input.size() && (input[end] & 0xc0) == 0x80) ++end;
        CHECK(vime_type(s, input.data() + start, end - start) == VIME_OK);
        ends.push_back(end);
        check();
    }
    // Romaji deletes whole kana, so the reference replays the same deletes.
    for (size_t erased = 1; language == VIME_ROMAJI && *vime_preedit(s); ++erased) {
        CHECK(vime_backspace(s) == VIME_OK && erased <= input.size());
        vime_session *fresh;
        CHECK(vime_session_create(d, language, &fresh) == VIME_OK);
        CHECK(vime_type(fresh, input.data(), input.size()) == VIME_OK);
        for (size_t i = 0; i < erased; ++i) CHECK(vime_backspace(fresh) == VIME_OK);
        vime_trim(s);
        equivalent(s, fresh);
        vime_session_destroy(fresh);
    }
    if (language == VIME_ROMAJI) ends.resize(1);
    while (ends.size() > 1) {
        CHECK(vime_backspace(s) == VIME_OK);
        // A completed Korean syllable is a single erase unit once the
        // active syllable has been removed. In 한글 this final unit is 한.
        if (language == VIME_KOREAN && ends.size() == 4) ends.resize(1);
        else ends.pop_back();
        check();
    }
    vime_session_destroy(s);
}

int main(int argc, char **argv) {
    vime_dictionary *d;
    CHECK(argc == 2 && vime_dictionary_map(argv[1], &d) == VIME_OK);
    ranking(d);
    compare(d, VIME_ZH, "nihaoshijiexi'an");
    compare(d, VIME_NINE_KEY, "6442664426");
    compare(d, VIME_JA, "かなへんかん");
    compare(d, VIME_ROMAJI, "konnichihagakkou");
    compare(d, VIME_KOREAN, "ㅎㅏㄴㄱㅡㄹ");
    compare(d, VIME_ENGLISH, "hello");
    vime_dictionary_close(d);
}
