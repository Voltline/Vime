#include "dictionary.hpp"
#include <charconv>
#include <fstream>
#include <iostream>
#include <memory>
#include <string_view>
#include <vector>

static vime_status step(vime_session *s, std::string_view action, const char **commit) {
    if (action == ":reset") {
        vime_reset(s);
        return VIME_OK;
    }
    if (action == ":raw") return vime_chinese_keys(s) ? VIME_OK : VIME_UNSUPPORTED;
    if (action == ":back") return vime_backspace(s);
    if (!action.starts_with(':')) return vime_type(s, action.data(), action.size());
    const auto pos = action.find('=');
    if (pos == action.npos) return VIME_INVALID_ARGUMENT;
    const auto command = action.substr(0, pos);
    if (command == ":choose") {
        auto count = vime_candidate_count(s);
        for (uint32_t i = 0; i < count; ++i) {
            vime_candidate candidate{};
            auto status = vime_candidate_at(s, i, &candidate);
            if (status != VIME_OK) return status;
            if (candidate.text == action.substr(pos + 1))
                return vime_select(s, candidate.revision, candidate.index, commit);
        }
        return VIME_OUT_OF_RANGE;
    }
    if (command == ":scheme") return vime_set_shuangpin(s, action.data() + pos + 1);
    if (command == ":reconvert") return vime_reconvert(s, action.data() + pos + 1);
    if (command == ":next") return vime_lock_next(s, action.data() + pos + 1);
    if (command == ":syllable") return vime_lock_syllable(s, action.data() + pos + 1);
    uint32_t value;
    auto end = action.data() + action.size();
    auto result = std::from_chars(action.data() + pos + 1, end, value);
    if (result.ec != std::errc{} || result.ptr != end) return VIME_INVALID_ARGUMENT;
    if (command == ":date") return vime_set_date(s, value);
    if (command == ":script") return vime_set_script(s, value);
    if (command == ":options") return vime_set_options(s, value);
    if (command == ":caret") return vime_set_caret(s, value);
    if (command == ":range") return vime_set_range(s, value);
    if (command != ":pick") return VIME_INVALID_ARGUMENT;
    vime_candidate candidate{};
    auto status = vime_candidate_at(s, value, &candidate);
    if (status != VIME_OK) return status;
    return vime_select(s, candidate.revision, candidate.index, commit);
}

#ifdef VIME_MODEL
#include "score.hpp"
#else
struct Scoring {};
#endif

static int replay(vime_dictionary *dictionary, std::string_view lang,
                  std::span<const std::string_view> actions, Scoring &scoring) {
    if (lang == "emoji" || lang == "jaNext") {
        auto query = lang == "emoji" ? vime_emoji_search : vime_japanese_next;
        auto status = query(dictionary, actions.front().data(), 12, [](void *, const char *word, const char *reading, uint32_t cost) {
            std::cout << word << '\t' << reading << '\t' << cost << '\n';
        }, nullptr);
        return status == VIME_OK ? 0 : 1;
    }
    vime_session *s;
    uint32_t layout = 0;
    for (uint32_t i = 1; i < std::size(vime::language_names); ++i)
        if (lang == vime::language_names[i]) layout = i;
    auto status = vime_session_create(dictionary, layout, &s);
    if (status != VIME_OK) return 1;
    std::unique_ptr<vime_session, decltype(&vime_session_destroy)> session(s, vime_session_destroy);
    for (size_t i = 0; i < actions.size(); ++i) {
        const char *commit = nullptr;
        status = step(s, actions[i], &commit);
        if (status != VIME_OK) {
            std::cerr << "step " << i + 1 << " failed, status=" << status << '\n';
            return 1;
        }
#ifdef VIME_MODEL
        if (i + 1 == actions.size()) scoring.rank(s, layout);
#endif
        vime_edit edit{};
        if (layout == VIME_ENGLISH && vime_take_edit(s, &edit) == VIME_OK)
            commit = edit.insert;
        std::cout << actions[i] << "\tcommit=" << (commit ? commit : "")
                  << "\tpreedit=" << vime_preedit(s) << '\n';
        std::cout << "  caret=" << vime_caret(s) << '\n';
        if (std::string_view(actions[i]) == ":raw") std::cout << "  raw=" << vime_chinese_keys(s) << '\n';
        std::cout << "  syllables=";
        if (vime_syllables(s, [](void *, const char *, const char *reading, uint32_t) {
                std::cout << ' ' << reading;
            }, nullptr) != VIME_OK) return 1;
        std::cout << '\n';
        const auto count = vime_candidate_count(s);
        for (uint32_t index = 0; index < count; ++index) {
            vime_candidate item{};
            if (vime_candidate_at(s, index, &item) != VIME_OK) return 1;
            std::cout << "  [" << index << "] " << item.text << " / " << item.reading
                      << "  keys=" << item.consumed << " cost=" << item.cost << '\n';
        }
    }
    return 0;
}

int main(int argc, char **argv) {
    const char *cache = nullptr;
    if (argc >= 3 && std::string_view(argv[1]) == "--cache-dir") {
        cache = argv[2];
        argc -= 2;
        argv += 2;
    }
    if (argc < 4) {
        std::cerr << "usage: vime-replay [--cache-dir DIRECTORY] file.vdict zh|ja KEY|:back|:reset|:range=N|:caret=N|:scheme=NAME|:pick=N|:choose=TEXT|:raw ...\n";
        return 2;
    }
    vime_dictionary *dictionary;
    if (vime_dictionary_map_cached(argv[1], cache, &dictionary) != VIME_OK) {
        std::cerr << "Cannot read dictionary\n";
        return 1;
    }
    std::unique_ptr<vime_dictionary, decltype(&vime_dictionary_close)> handle(dictionary, vime_dictionary_close);
    Scoring scoring;
    if (std::string_view(argv[2]) != "--batch") {
        std::vector<std::string_view> actions(argv + 3, argv + argc);
        return replay(dictionary, argv[2], actions, scoring);
    }
#ifdef VIME_MODEL
    if (argc == 7) {
        if (!scoring.open(argv[4], argv[5], argv[6])) {
            std::cerr << "Cannot load scorer\n";
            return 1;
        }
    } else
#endif
    if (argc != 4) return 2;
    std::ifstream stream(argv[3]);
    if (!stream) return 1;
    std::string line;
    size_t count = 0;
    while (std::getline(stream, line)) {
        if (line.empty()) continue;
        if (line.find('\0') != line.npos) return 2;
        std::vector<std::string_view> fields;
        auto start = line.data();
        for (auto &c : line) {
            if (c != '\t') continue;
            c = 0;
            fields.emplace_back(start);
            start = &c + 1;
        }
        fields.emplace_back(start);
        if (fields.size() < 2) return 2;
        std::cout << "@case " << count++ << '\n';
        auto rc = replay(dictionary, fields.front(), std::span(fields).subspan(1), scoring);
        if (rc) return rc;
    }
    return count && stream.eof() ? 0 : 2;
}
