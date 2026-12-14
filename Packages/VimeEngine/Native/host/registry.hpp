#pragma once
#include "management.hpp"
#include "japanese.hpp"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace vime {
struct Registration {
    std::string reading, surface;
    bool shortcut = false;
    auto operator<=>(const Registration &) const = default;

    // Native entries are identified by content, including the shortcut kind.
    // Expose a stable UUIDv8 for clients that key their editable rows by UUID.
    std::string id() const {
        uint64_t a = 14695981039346656037ull, b = 0x9e3779b97f4a7c15ull;
        for (unsigned char c : reading + '\0' + surface + char(shortcut)) {
            a = (a ^ c) * 1099511628211ull;
            b = (b + c + (a >> 32)) * 0x9e3779b97f4a7c15ull;
        }
        std::string out;
        for (auto x : {a, b}) for (int shift = 60; shift >= 0; shift -= 4) {
            auto n = out.size();
            if (n == 8 || n == 13 || n == 18 || n == 23) out += '-';
            unsigned nibble = (x >> shift) & 15;
            if (out.size() == 14) nibble = 8;
            if (out.size() == 19) nibble = 8 | (nibble & 3);
            out += "0123456789ABCDEF"[nibble];
        }
        return out;
    }
};

struct Registry {
    const vime_dictionary *dictionary;
    bool japanese;
    std::set<Registration> entries;
    unsigned skipped = 0;
    std::map<Registration, std::string> identifiers{};

    std::string identifier(const Registration &row) const {
        auto it = identifiers.find(row);
        return it == identifiers.end() ? row.id() : it->second;
    }

    uint32_t language() const { return japanese ? VIME_JA : VIME_ZH; }

    bool append(std::string_view raw, std::string_view value, bool shortcut, std::string id = {}) {
        auto surface = trimmed(value);
        std::u32string chars;
        if (surface.empty() || surface.size() > 1024 || !decode(surface, chars) || chars.size() > 128) return false;
        std::string reading;
        if (japanese) {
            KanaInput kana;
            if (raw.size() > 2048 || !decode(trimmed(raw), kana.keys) || kana.keys.size() > 512) return false;
            for (auto &c : kana.keys) if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
            if (!transcribe(kana, true) || kana.kana.empty() || kana.kana.size() > 64) return false;
            for (auto c : kana.kana) if ((c < U'ぁ' || c > U'ゖ') && c != U'ー') return false;
            reading = encode(kana.kana);
        } else {
            reading = normalize_pinyin(dictionary, raw);
            if (reading.empty() || shortcut) return false;
        }
        auto [entry, fresh] = entries.insert({reading, std::string(surface), shortcut});
        if (!fresh) ++skipped;
        if (fresh && !id.empty()) {
            if (!valid_uuid(id)) throw VIME_INVALID_INPUT;
            for (auto &c : id) if (c >= 'a' && c <= 'f') c += 'A' - 'a';
            identifiers.emplace(*entry, std::move(id));
        }
        if (entries.size() > 1024) throw VIME_OUT_OF_RANGE;
        return true;
    }

    void parse_lines(std::string_view text) {
        while (!text.empty()) {
            auto row = take_field(text, '\n');
            if (trimmed(row).empty() || trimmed(row).starts_with(japanese ? '!' : '#')) continue;
            auto a = take_field(row, '\t');
            auto b = take_field(row, '\t');
            auto part = trimmed(take_field(row, '\t'));
            if (japanese) {
                if (part == "抑制単語" || !append(a, b, part == "短縮よみ" || part == "短縮読み")) ++skipped;
            } else if (!append(b, a, false)) ++skipped;
        }
        if (entries.empty()) throw VIME_INVALID_INPUT;
    }

    bool owns(const PersonalKey &k) const {
        return k.language == language() && (k.kind == VIME_REGISTERED || (japanese && k.kind == VIME_SHORTCUT));
    }
    void collect(const PersonalWords &words) {
        for (const auto &[k, value] : words) if (owns(k)) {
            auto it = entries.insert({k.reading, k.text, k.kind == VIME_SHORTCUT}).first;
            if (!value.uuid.empty()) identifiers.emplace(*it, value.uuid);
        }
    }
    std::string serialize(bool json = true) const {
        std::string body;
        std::set<std::string> ids;
        for (const auto &row : entries) {
            if (!json) {
                if (japanese) body += row.reading + "\t" + row.surface + (row.shortcut ? "\t短縮よみ\t\n" : "\t固有名詞\t\n");
                else body += row.surface + "\t" + row.reading + "\n";
                continue;
            }
            auto id = identifier(row);
            if (!ids.insert(id).second) throw VIME_INVALID_INPUT;
            auto item = "{\"id\":" + quote(id);
            if (japanese) {
                std::u32string kana;
                decode(row.reading, kana);
                for (auto &c : kana) if (c >= U'ぁ' && c <= U'ゖ') c += 0x60;
                item += ",\"reading\":" + quote(encode(kana)) + ",\"surface\":" + quote(row.surface) +
                    ",\"kind\":" + quote(row.shortcut ? "shortcut" : "word");
            } else item += ",\"pinyin\":" + quote(row.reading) + ",\"text\":" + quote(row.surface);
            add(body, item + "}");
        }
        if (!json) return body;
        auto archive = "{\"version\":1,\"entries\":[" + body + "]}";
        if (archive.size() > 1024 * 1024) throw VIME_OUT_OF_RANGE;
        return archive;
    }

    unsigned apply(PersonalWords &words, bool merge) const {
        Registry combined{dictionary, japanese};
        if (merge) combined.collect(words);
        size_t previous = combined.entries.size();
        for (const auto &entry : entries) {
            if (combined.entries.insert(entry).second && identifiers.contains(entry))
                combined.identifiers.emplace(entry, identifiers.at(entry));
        }
        if (combined.entries.size() > 1024) throw VIME_OUT_OF_RANGE;
        combined.serialize();
        if (!merge) std::erase_if(words, [&](auto &entry) { return owns(entry.first); });
        for (const auto &entry : entries) {
            auto put = [&](const std::string &keys) {
                words.try_emplace({language(), keys, entry.reading, entry.surface,
                                   entry.shortcut ? VIME_SHORTCUT : VIME_REGISTERED}, PersonalValue{1, 0, identifiers.contains(entry) ? identifiers.at(entry) : std::string{}});
            };
            if (japanese) put(entry.reading);
            else {
                put(spelling(entry.reading));
                if (entry.reading.find(' ') != entry.reading.npos) put(spelling(entry.reading, true));
            }
        }
        return unsigned(combined.entries.size() - previous);
    }
};

// Android copies a user-selected document to a temporary file in its
// cache directory. Never use the supplied path as an arbitrary destination.
struct ExchangeFile {
    std::string path;
    ExchangeFile(std::string cache, std::string file, std::string_view prefix) : path(std::move(file)) {
        if (cache.ends_with("/vime")) cache.resize(cache.size() - 5);
        auto slash = path.rfind('/');
        if (cache.empty() || slash == path.npos || path.substr(0, slash) != cache ||
            !std::string_view(path).substr(slash + 1).starts_with(prefix)) throw VIME_INVALID_ARGUMENT;
    }
    std::string read(size_t limit) const {
        int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
        if (fd < 0) throw VIME_IO_ERROR;
        struct Guard { int fd; ~Guard() { close(fd); } } guard{fd};
        struct stat st{};
        if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 || uint64_t(st.st_size) > limit)
            throw VIME_INVALID_INPUT;
        std::string bytes(st.st_size, '\0');
        if (::read(fd, bytes.data(), bytes.size()) != st.st_size) throw VIME_IO_ERROR;
        return bytes;
    }
    void write(std::string_view bytes) const {
        int fd = ::open(path.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (fd < 0) throw VIME_IO_ERROR;
        bool ok = ::write(fd, bytes.data(), bytes.size()) == ssize_t(bytes.size());
        if (close(fd) || !ok) { unlink(path.c_str()); throw VIME_IO_ERROR; }
    }
};
} // namespace vime
