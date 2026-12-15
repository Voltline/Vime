#pragma once
#include "dictionary.hpp"
#include <map>
#include <functional>
#include <set>

namespace vime {
struct PersonalKey {
    uint32_t language;
    std::string keys, reading, text;
    uint32_t kind;
    auto operator<=>(const PersonalKey &) const = default;
};
struct PersonalValue {
    uint32_t count;
    uint64_t last;
    std::string uuid{};
};

inline bool valid_uuid(std::string_view value) {
    if (value.size() != 36) return false;
    for (size_t i = 0; i < value.size(); ++i) {
        char c = value[i];
        bool hyphen = i == 8 || i == 13 || i == 18 || i == 23;
        if (hyphen ? c != '-' : !((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') ||
                                  (c >= 'a' && c <= 'f'))) return false;
    }
    return true;
}

using PersonalWords = std::map<PersonalKey, PersonalValue>;

class Personal {
    struct Snapshot {
        PersonalWords words;
        std::set<uint64_t> seen;
    } data;
    std::string path;
    vime_status read(Snapshot &out) const;
    vime_status save(const Snapshot &next, bool preview) const;
public:
    enum class Mode { Delta, Snapshot, Preview };
    explicit Personal(std::string file): path(std::move(file)) {}
    vime_status open() {
        Snapshot next;
        auto status = read(next);
        if (status == VIME_OK) data = std::move(next);
        return status;
    }
    vime_status apply(std::span<const vime_user_event> events, uint32_t &applied,
                      uint64_t clear = 0, uint64_t undo = 0, const PersonalKey *forget = nullptr,
                      Mode mode = Mode::Delta);
    const PersonalWords &words() const { return data.words; }
    vime_status edit(const std::function<vime_status(PersonalWords &)> &change);
    std::vector<Suggestion> query(uint32_t language, const std::string &keys) const;
    std::vector<Suggestion> query_prefix(uint32_t language, std::string_view jamo_prefix) const;
};
} // namespace vime

struct vime_store {
    std::shared_ptr<vime::Personal> data;
};
