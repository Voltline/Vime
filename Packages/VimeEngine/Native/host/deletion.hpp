#pragma once
#include "presentation.hpp"
#include "numeric.hpp"
#include "caret.hpp"

namespace vime {
// Android sends a fresh, bounded document window after applying each edit.
// Continue the gesture only if that window agrees with the predicted suffix.
struct Deletion {
    std::shared_ptr<DeleteHistory> composition;
    std::string document, before, after, suffix;
    std::vector<std::string> clusters;
    bool active = false, clipped = false;
    size_t removed = 0;

    void observe(std::string id, std::string left, std::string right) {
        if (composition && document.empty()) { document = id; after = right; }
        bool matches = clipped ? left.ends_with(before) : left == before;
        if (id != document || after != right || (active && !composition && !matches)) *this = {};
        document = std::move(id);
        after = std::move(right);
        if (!active) before = std::move(left);
    }
    void begin(vime_session *session, bool composing) {
        composition = composing ? begin_steps(session) : nullptr;
        suffix.clear();
        removed = 0;
        clipped = utf16_length(before) >= 64;
        active = true;
    }

    template<class Edits>
    std::string step(vime_session *s, NumericTail &tail, int value, Edits &edits) {
        if (!active) return {};
        if (composition) {
            if (value < 0 && tail.active()) {
                auto count = std::min<size_t>(-int64_t(value), tail.keys.size());
                suffix.insert(0, tail.keys.substr(tail.keys.size() - count));
                tail.keys.resize(tail.keys.size() - count);
                tail.revision = refresh_candidates(s);
                value += int(count);
            }
            auto undo = value > 0 ? std::min<size_t>(value, deleted_count(*composition)) : 0;
            auto taken = delete_keys(s, *composition, value);
            if (value > int(undo) && !suffix.empty()) {
                size_t count = std::min<size_t>(value - int(undo), suffix.size());
                tail.keys += suffix.substr(0, count);
                suffix.erase(0, count);
                tail.revision = refresh_candidates(s);
            }
            return taken + suffix;
        }
        if (value < 0) {
            auto count = std::min<size_t>(-int64_t(value), clusters.size() - removed);
            edits.remove(count);
            for (size_t i = 0; i < count; ++i) {
                const auto &part = clusters[clusters.size() - ++removed];
                before.resize(before.size() - part.size());
            }
        } else if (value > 0) {
            auto count = std::min<size_t>(value, removed);
            std::string restored;
            for (size_t i = 0; i < count; ++i) restored += clusters[clusters.size() - removed--];
            before += restored;
            edits.insert(restored);
        }
        std::string taken;
        for (size_t i = clusters.size() - removed; i < clusters.size(); ++i) taken += clusters[i];
        return taken;
    }
};
} // namespace vime
