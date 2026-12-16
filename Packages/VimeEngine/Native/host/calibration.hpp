#pragma once
#include "dictionary.hpp"
#include <chrono>
#include <cmath>
#include <map>
#include <optional>
#include <cstdio>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace vime {
struct KeyBody {
    char32_t letter;
    double x, y, w, h;
    double dx(double px) const { return (px - x) / w - 0.5; }
    double dy(double py) const { return (py - y) / h - 0.5; }
    bool anchored(double px, double py) const {
        return std::abs(dx(px)) <= 0.35 && std::abs(dy(py)) <= 0.35;
    }
};
struct Touch {
    double x, y;
    unsigned bucket;
    KeyBody body;
    bool reassigned;
};
struct KeyHit {
    KeyBody body;
    bool calibrated = false, corrected = false;
};

// Keep only normalized aggregate offsets on disk. The gesture history never
// crosses an input field boundary, including pending neighbour corrections.
class Calibration {
    using Clock = std::chrono::steady_clock;
    struct Model {
        unsigned n = 0;
        double x = 0, y = 0;
        void learn(double dx, double dy, bool fix, bool pad = false) {
            const double alpha = pad
                ? std::max(fix ? 0.08 : 0.025, 0.5 / (n + 4))
                : std::max(fix ? 0.14 : 0.05, 1.0 / (n + 1));
            n = std::min(65535u, n + 1);
            x = std::clamp(x + alpha * (dx - x), -0.28, 0.28);
            y = std::clamp(y + alpha * (dy - y), -0.22, 0.22);
        }
        double weight(bool pad = false) const {
            if (pad) return n < 10 ? 0 : 0.5 * n / (n + 24.0);
            return n < 3 ? 0 : n / (n + 8.0);
        }
    };
    using Id = std::pair<unsigned, char32_t>;
    static constexpr size_t limit = 2048;
    std::map<Id, Model> models;
    std::vector<Touch> pending;
    std::vector<std::pair<Touch, Clock::time_point>> removed;
    bool dirty = false;

    void learn(const Touch &tap, KeyBody target, bool fix) {
        auto x = target.dx(tap.x), y = target.dy(tap.y);
        if (std::abs(x) > 1.10 || std::abs(y) > 1.00) return;
        Id id{tap.bucket, target.letter};
        if (models.size() == limit && !models.contains(id)) return;
        models[id].learn(x, y, fix, (tap.bucket & 8) != 0);
        dirty = true;
    }

public:
    void clear() { pending.clear(); removed.clear(); }
    void record(Touch tap, Clock::time_point now = Clock::now()) {
        if (!removed.empty() && !tap.reassigned) {
            auto &[old, time] = removed.back();
            auto &a = old.body;
            auto &b = tap.body;
            if (now - time <= std::chrono::milliseconds(1800) && old.bucket == tap.bucket &&
                !old.reassigned && a.letter != b.letter &&
                std::abs(a.x + a.w / 2 - b.x - b.w / 2) <= b.w * 1.6 &&
                std::abs(a.y + a.h / 2 - b.y - b.h / 2) <= b.h * 1.4)
                learn(old, b, true);
        }
        removed.clear();
        if (pending.size() == 64) pending.erase(pending.begin());
        pending.push_back(tap);
    }
    void backspace(Clock::time_point now = Clock::now()) {
        if (pending.empty() || removed.size() >= 3) { clear(); return; }
        removed.emplace_back(pending.back(), now);
        pending.pop_back();
    }
    void commit() {
        for (auto &tap : pending) if (!tap.reassigned) learn(tap, tap.body, false);
        clear();
    }

    template<class Prior>
    KeyHit resolve(double x, double y, unsigned bucket, const KeyBody &raw, std::span<const KeyBody> keys,
                   int interval, Prior prior) const {
        if (raw.anchored(x, y)) return {raw};
        const bool pad = (bucket & 8) != 0;
        const double scale = interval >= 500 ? 0.78 : 1.0;
        auto likelihood = [&](const KeyBody &key) {
            auto it = models.find({bucket, key.letter});
            Model m = it == models.end() ? Model{} : it->second;
            const double w = m.weight(pad) * scale;
            auto dx = key.dx(x) - m.x * w;
            auto dy = key.dy(y) - m.y * w;
            return -0.5 * (dx * dx / 0.044 + dy * dy / 0.032);
        };
        auto nearby = [&](const KeyBody &key) {
            return std::abs(key.dx(x)) <= 1.15 && std::abs(key.dy(y)) <= 1.15;
        };
        if (!nearby(raw)) return {raw};
        KeyHit hit{raw};
        double original = likelihood(raw), best = original;
        bool trained = false;
        for (auto &key : keys) {
            if (!nearby(key)) continue;
            auto it = models.find({bucket, key.letter});
            if (it != models.end() && it->second.weight(pad) > 0.0) trained = true;
            auto score = likelihood(key);
            if (score > best) { best = score; hit.body = key; }
        }
        bool inside = std::abs(raw.dx(x)) <= 0.5 && std::abs(raw.dy(y)) <= 0.5;
        if (!trained || (inside && best < original + 1)) hit.body = raw;
        hit.calibrated = hit.body.letter != raw.letter;
        if (hit.body.anchored(x, y) || prior(hit.body.letter)) return hit;
        const auto start = hit.body.letter;
        best = likelihood(hit.body) - (interval > 0 && interval < 140 ? 2.4 : 1.6);
        for (auto &key : keys) {
            if (key.letter == start || !nearby(key)) continue;
            double score = likelihood(key);
            if (score > best && prior(key.letter)) { best = score; hit.body = key; hit.corrected = true; }
        }
        return hit;
    }

    // v1 stores five little-endian 32-bit values per key, including signed
    // offsets shifted by one key width and quantized to 1/10000.
    void load(const std::string &path) {
        if (path.empty()) return;
        int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
        if (fd < 0) return;
        struct stat st{};
        bool valid = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size >= 8 &&
                     st.st_size <= off_t(8 + limit * 20) && (st.st_size - 8) % 20 == 0;
        std::vector<uint8_t> bytes(valid ? st.st_size : 0);
        if (valid) valid = read(fd, bytes.data(), bytes.size()) == st.st_size;
        close(fd);
        if (!valid) return;
        size_t at = 0;
        auto get = [&] {
            uint32_t value = 0;
            for (int shift = 0; shift < 32; shift += 8) value |= uint32_t(bytes[at++]) << shift;
            return value;
        };
        if (get() != 0x31435456 || get() != checksum(std::span(bytes).subspan(8))) return;
        decltype(models) loaded;
        while (at < bytes.size()) {
            auto bucket = get(), key = get(), n = get(), x = get(), y = get();
            if (bucket >= 32 || !key || key > 0x10ffff || (key >= 0xd800 && key <= 0xdfff) ||
                !n || n > 65535 || x < 7200 || x > 12800 || y < 7800 || y > 12200) return;
            if (!loaded.emplace(Id{bucket, key}, Model{n, x / 10000.0 - 1, y / 10000.0 - 1}).second) return;
        }
        models.swap(loaded);
    }
    bool flush(const std::string &path) {
        clear();
        if (!dirty || path.empty()) return true;
        std::vector<uint8_t> bytes;
        auto put = [&](uint32_t value) {
            for (int shift = 0; shift < 32; shift += 8) bytes.push_back(uint8_t(value >> shift));
        };
        put(0x31435456);
        put(0);
        for (auto &[id, m] : models) {
            put(id.first); put(id.second); put(m.n);
            put(uint32_t(std::lround((m.x + 1) * 10000)));
            put(uint32_t(std::lround((m.y + 1) * 10000)));
        }
        auto crc = checksum(std::span(bytes).subspan(8));
        for (int i = 0; i < 4; ++i) bytes[4 + i] = uint8_t(crc >> (8 * i));
        auto temp = path + ".XXXXXX";
        int fd = mkstemp(temp.data());
        if (fd < 0) return false;
        bool saved = write(fd, bytes.data(), bytes.size()) == ssize_t(bytes.size());
        if (close(fd) || !saved || rename(temp.c_str(), path.c_str())) {
            unlink(temp.c_str());
            return false;
        }
        dirty = false;
        return true;
    }
};
} // namespace vime
