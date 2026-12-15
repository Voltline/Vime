#include "personal.hpp"
#include <cerrno>
#include <charconv>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

namespace vime {
namespace {
constexpr size_t max_file = 32 * 1024 * 1024;
constexpr uint32_t max_count = 1'000'000;
struct File {
    int fd;
    ~File() { if (fd >= 0) close(fd); }
};
struct Temporary {
    std::string path;
    ~Temporary() { if (!path.empty()) unlink(path.c_str()); }
};
bool valid(const PersonalKey &item) {
    if (!item.language || (item.language > VIME_JYUTPING && item.language != VIME_KOREAN &&
        item.language != VIME_ENGLISH)) return false;
    if (item.kind != VIME_LEARNED && item.kind != VIME_REGISTERED && item.kind != VIME_SHORTCUT)
        return false;
    std::u32string chars;
    for (auto value : {&item.keys, &item.reading, &item.text}) {
        if (value->empty() || value->size() > 1024 || !decode(*value, chars)) return false;
        if (value == &item.keys && chars.size() > max_input) return false;
    }
    return true;
}

uint32_t digest(std::string_view data) {
    return checksum({reinterpret_cast<const uint8_t *>(data.data()), data.size()});
}
template<class T> bool number(std::string_view s, T &out) {
    const auto r = std::from_chars(s.data(), s.data() + s.size(), out);
    return r.ec == std::errc{} && r.ptr == s.data() + s.size();
}
bool field(std::string_view &src, std::string_view &value, char separator) {
    auto pos = src.find(separator);
    if (pos == src.npos) return false;
    value = src.substr(0, pos);
    src.remove_prefix(pos + 1);
    return true;
}
} // namespace

vime_status Personal::read(Snapshot &out) const {
    if (path.empty()) { out = data; return VIME_OK; }
    File file{::open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW)};
    if (file.fd < 0) return errno == ENOENT ? VIME_OK : VIME_IO_ERROR;
    struct stat info{};
    if (fstat(file.fd, &info) || !S_ISREG(info.st_mode)) return VIME_IO_ERROR;
    if (info.st_size <= 0 || uint64_t(info.st_size) > max_file) return VIME_CORRUPT_STORE;
    std::string buffer(size_t(info.st_size), '\0');
    size_t offset = 0;
    while (offset < buffer.size()) {
        auto n = ::read(file.fd, buffer.data()+offset, buffer.size()-offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return VIME_IO_ERROR;
        offset += size_t(n);
    }
    std::string_view body(buffer), line;
    uint32_t hash;
    if (!field(body, line, '\n') || (!line.starts_with("VUSR1\t") && !line.starts_with("VUSR2\t")) || !number(line.substr(6), hash) ||
        digest(body) != hash) return VIME_CORRUPT_STORE;
    const bool with_ids = line.starts_with("VUSR2\t");
    while (!body.empty()) {
        if (!field(body, line, '\n')) return VIME_CORRUPT_STORE;
        if (line.starts_with("E\t")) {
            uint64_t id;
            if (!number(line.substr(2), id) || !id || !out.seen.insert(id).second) return VIME_CORRUPT_STORE;
            continue;
        }
        std::string_view fields[6];
        for (auto &part : fields) if (!field(line, part, '\t')) return VIME_CORRUPT_STORE;
        PersonalValue value{};
        if (with_ids && line.find('\t') != line.npos) {
            std::string_view surface;
            if (!field(line, surface, '\t') || !valid_uuid(line)) return VIME_CORRUPT_STORE;
            value.uuid = line;
            line = surface;
        }
        PersonalKey key{0, std::string(fields[4]), std::string(fields[5]), std::string(line), 0};
        if (!number(fields[0], key.language) || !number(fields[1], key.kind) ||
            !number(fields[2], value.count) || !value.count || value.count > max_count ||
            !number(fields[3], value.last) || (value.last && !out.seen.contains(value.last)) ||
            (!value.uuid.empty() && key.kind != VIME_REGISTERED && key.kind != VIME_SHORTCUT) ||
            !valid(key) || !out.words.emplace(std::move(key), value).second) return VIME_CORRUPT_STORE;
    }
    return VIME_OK;
}

vime_status Personal::save(const Snapshot &next, bool preview) const {
    if (path.empty()) return VIME_OK;
    std::string body;
    bool with_ids = false;
    for (auto id : next.seen) body += "E\t" + std::to_string(id) + "\n";
    for (const auto &[k, v] : next.words) {
        body += std::to_string(k.language) + '\t' + std::to_string(k.kind) + '\t' +
                std::to_string(v.count) + '\t' + std::to_string(v.last) + '\t' +
                k.keys + '\t' + k.reading + '\t' + k.text;
        if (!v.uuid.empty()) {
            if (!valid_uuid(v.uuid) || (k.kind != VIME_REGISTERED && k.kind != VIME_SHORTCUT))
                return VIME_INVALID_INPUT;
            body += '\t' + v.uuid;
            with_ids = true;
        }
        body += '\n';
        if (body.size() > max_file) return VIME_OUT_OF_RANGE;
    }
    body.insert(0, (with_ids ? "VUSR2\t" : "VUSR1\t") + std::to_string(digest(body)) + '\n');
    if (body.size() > max_file) return VIME_OUT_OF_RANGE;
    if (preview) return VIME_OK;
    Temporary temp{path + ".tmp.XXXXXX"};
    File file{mkstemp(temp.path.data())};
    if (file.fd < 0) { temp.path.clear(); return VIME_IO_ERROR; }
    size_t offset = 0;
    while (offset < body.size()) {
        auto n = ::write(file.fd, body.data()+offset, body.size()-offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return VIME_IO_ERROR;
        offset += size_t(n);
    }
    if (fsync(file.fd)) return VIME_IO_ERROR;
    // Keep the previous snapshot available until the staged file parses.
    Personal staged(temp.path);
    auto status = staged.open();
    if (status != VIME_OK) return status;
    if (rename(temp.path.c_str(), path.c_str())) return VIME_IO_ERROR;
    temp.path.clear();
    return VIME_OK;
}

// Management edits share the writer lock and atomic replacement used for
// acknowledged events. Preserve the receipt set even when clearing a language.
vime_status Personal::edit(const std::function<vime_status(PersonalWords &)> &change) {
    File lock{-1};
    if (!path.empty()) {
        lock.fd = ::open((path + ".lock").c_str(), O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (lock.fd < 0 || flock(lock.fd, LOCK_EX)) return VIME_IO_ERROR;
    }
    Snapshot next;
    auto status = read(next);
    if (status != VIME_OK) return status;
    if ((status = change(next.words)) != VIME_OK) return status;
    for (const auto &[key, value] : next.words)
        if (!valid(key) || !value.count || value.count > max_count ||
            (value.last && !next.seen.contains(value.last))) return VIME_INVALID_INPUT;
    if ((status = save(next, false)) != VIME_OK) return status;
    data = std::move(next);
    return VIME_OK;
}

vime_status Personal::apply(std::span<const vime_user_event> events, uint32_t &applied,
                            uint64_t clear, uint64_t undo, const PersonalKey *forget, Mode mode) {
    applied = 0;
    File lock{-1};
    const bool preview = mode == Mode::Preview;
    if (!preview && !path.empty()) {
        lock.fd = ::open((path + ".lock").c_str(), O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (lock.fd < 0 || flock(lock.fd, LOCK_EX)) return VIME_IO_ERROR;
    }
    Snapshot next;
    auto status = read(next);
    if (status != VIME_OK) return status;
    uint32_t changes = 0;
    if (forget) changes += next.words.erase(*forget);
    if (clear && next.seen.insert(clear).second) {
        std::erase_if(next.words, [](const auto &item) { return item.first.kind == VIME_LEARNED; });
        ++changes;
    }
    if (undo) {
        for (auto it = next.words.begin(); it != next.words.end(); ++it) {
            if (it->second.last != undo || it->first.kind != VIME_LEARNED) continue;
            it->second.last = 0;
            if (--it->second.count == 0) next.words.erase(it);
            ++changes;
            break;
        }
    }
    for (const auto &event : events) {
        if (!event.event_id || !event.keys || !event.reading || !event.text || !event.count)
            return VIME_INVALID_INPUT;
        PersonalKey key{event.language, event.keys, event.reading, event.text, event.kind};
        if (!valid(key)) return VIME_INVALID_INPUT;
        if (!next.seen.insert(event.event_id).second) continue;
        if (event.count < 0) next.words.erase(key);
        else {
            auto &value = next.words[key];
            if (event.kind == VIME_LEARNED) {
                // Exported frequencies and pending imports are absolute. Only
                // acknowledged keystrokes and direct event imports are deltas.
                auto incoming = uint32_t(event.count);
                if (incoming > max_count) return VIME_OUT_OF_RANGE;
                if (mode != Mode::Delta) value.count = std::max(value.count, incoming);
                else {
                    if (incoming > max_count - value.count) return VIME_OUT_OF_RANGE;
                    value.count += incoming;
                }
            } else value.count = 1;
            value.last = event.event_id;
        }
        ++changes;
    }
    if (changes && (status = save(next, preview)) != VIME_OK) return status;
    if (!preview) data = std::move(next);
    applied = changes;
    return VIME_OK;
}

std::vector<Suggestion> Personal::query(uint32_t language, const std::string &keys) const {
    std::vector<Suggestion> result;
    if (keys.empty()) return result;
    auto first = data.words.lower_bound({language, keys, {}, {}, 0});
    for (auto it = first; it != data.words.end(); ++it) {
        const auto &[key, value] = *it;
        if (key.language != language || key.keys != keys) break;
        uint32_t cost = key.kind == VIME_LEARNED ? 1001 - std::min(1000u, value.count) : 0;
        result.push_back({key.text, key.reading, cost, key.kind});
    }
    std::sort(result.begin(), result.end(), [](const auto &a, const auto &b) {
        return std::tie(a.cost, a.text, a.reading) < std::tie(b.cost, b.text, b.reading);
    });
    if (result.size() > 32) result.resize(32);
    return result;
}

std::vector<Suggestion> Personal::query_prefix(uint32_t language, std::string_view jamo_prefix) const {
    std::vector<Suggestion> result;
    if (jamo_prefix.empty()) return result;
    auto first = data.words.lower_bound({language, {}, {}, {}, 0});
    for (auto it = first; it != data.words.end(); ++it) {
        const auto &[key, value] = *it;
        if (key.language != language) break;
        if (!key.reading.starts_with(jamo_prefix)) continue;
        uint32_t cost = key.kind == VIME_LEARNED ? 1001 - std::min(1000u, value.count) : 0;
        result.push_back({key.text, key.reading, cost, key.kind});
    }
    std::sort(result.begin(), result.end(), [](const auto &a, const auto &b) {
        return std::tie(a.cost, a.text, a.reading) < std::tie(b.cost, b.text, b.reading);
    });
    if (result.size() > 32) result.resize(32);
    return result;
}
} // namespace vime
