#include "personal.hpp"
#include <charconv>
#include <iostream>
#include <filesystem>
#include <memory>
#include <string>
#include <vector>

template<class T> bool parse(const std::string &text, T &out) {
    const auto end = text.data() + text.size();
    auto result = std::from_chars(text.data(), end, out);
    return result.ec == std::errc{} && result.ptr == end;
}

int main(int argc, char **argv) {
    using Mode = vime::Personal::Mode;
    if (argc == 3 && std::string_view(argv[1]) == "--verify") {
        std::error_code error;
        if (!std::filesystem::is_regular_file(argv[2], error)) return 1;
        vime_store *store = nullptr;
        if (vime_store_open(argv[2], &store) != VIME_OK) return 1;
        vime_store_close(store);
        return 0;
    }
    Mode mode = Mode::Delta;
    if (argc == 3 && std::string_view(argv[1]) == "--snapshot") mode = Mode::Snapshot;
    else if (argc == 3 && std::string_view(argv[1]) == "--preview") mode = Mode::Preview;
    else if (argc != 2) {
        std::cerr << "usage: vime-user [--snapshot|--preview] destination.vusr < events.tsv\n";
        return 2;
    }
    std::string line;
    if (!std::getline(std::cin, line) || line != "VIME-EVENTS\t1") return 2;
    struct Input { std::string keys, reading, text; };
    std::vector<Input> rows;
    std::vector<vime_user_event> events;
    while (std::getline(std::cin, line)) {
        if (line.size() > 4096 || line.find('\0') != line.npos || events.size() >= 100000) return 2;
        std::string fields[7];
        size_t start = 0;
        for (int i = 0; i < 7; ++i) {
            const auto end = line.find('\t', start);
            if ((end == line.npos) != (i == 6)) return 2;
            fields[i] = line.substr(start, end-start);
            start = end + 1;
        }
        auto &event = events.emplace_back();
        if (!parse(fields[0], event.event_id) || !parse(fields[1], event.language) ||
            !parse(fields[2], event.kind) || !parse(fields[3], event.count)) return 2;
        rows.push_back({fields[4], fields[5], fields[6]});
    }
    if (!std::cin.eof() || events.empty()) return 2;
    for (size_t i = 0; i < rows.size(); ++i) {
        events[i].keys = rows[i].keys.c_str();
        events[i].reading = rows[i].reading.c_str();
        events[i].text = rows[i].text.c_str();
    }
    vime_store *handle;
    const char *path = argv[argc - 1];
    if (vime_store_open(path, &handle) != VIME_OK) return 1;
    std::unique_ptr<vime_store, decltype(&vime_store_close)> store(handle, vime_store_close);
    uint32_t applied = 0;
    if (handle->data->apply(events, applied, 0, 0, nullptr, mode) != VIME_OK) return 1;
    vime_store *verify;
    if (vime_store_open(path, &verify) != VIME_OK) return 1;
    vime_store_close(verify);
    std::cout << applied << '\n';
}
