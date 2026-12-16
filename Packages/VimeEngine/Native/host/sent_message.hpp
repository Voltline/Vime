#pragma once
#include "dictionary.hpp"
#include <chrono>
#include <string>
#include <string_view>

namespace vime {

// Mirrors Shared/Input/KeyboardSentMessage.swift: keeps the last message sent
// from the active chat field in memory only (max 64 scalars, 600s TTL) so the
// first sentence of the next message still has context for model ranking.
class SentMessage {
    using Clock = std::chrono::steady_clock;
    static constexpr size_t limit = 64;
    static constexpr auto lifetime = std::chrono::seconds(600);

    struct Snapshot {
        bool valid = false;
        std::string doc, before, after;
    } snapshot_;

    bool has_sent_ = false;
    std::string sent_text_, sent_doc_, cached_context_;
    Clock::time_point sent_at_{};

    static bool is_space(char32_t c) {
        return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == 0x3000;
    }

    static bool is_trailing_punct(char32_t c) {
        if (is_space(c)) return true;
        static constexpr std::u32string_view marks = U"。．！？!?.，,、；;…~～";
        return marks.find(c) != marks.npos;
    }

    static bool is_sentence_break(char32_t c) {
        static constexpr std::u32string_view breaks = U"。．！？!?\n\r";
        return breaks.find(c) != breaks.npos;
    }

    static bool decode_text(std::string_view bytes, std::u32string &out) {
        out.clear();
        for (size_t i = 0; i < bytes.size();) {
            const auto lead = static_cast<uint8_t>(bytes[i++]);
            if (lead < 0x80) {
                if ((lead < 0x20 && lead != '\t' && lead != '\n' && lead != '\r') || lead == 0x7f) return false;
                out.push_back(lead);
                continue;
            }
            if (lead < 0xc2 || lead > 0xf4) return false;
            const unsigned extra = lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 3;
            char32_t scalar = lead & (0x3f >> extra);
            if (bytes.size() - i < extra) return false;
            for (unsigned j = 0; j < extra; ++j) {
                const auto byte = static_cast<uint8_t>(bytes[i++]);
                if ((byte & 0xc0) != 0x80) return false;
                scalar = (scalar << 6) | (byte & 0x3f);
            }
            if ((extra == 2 && scalar < 0x800) || (extra == 3 && scalar < 0x10000) ||
                (scalar >= 0xd800 && scalar <= 0xdfff) || scalar > 0x10ffff) return false;
            out.push_back(scalar);
        }
        return true;
    }

    static bool all_whitespace(std::string_view s) {
        std::u32string u;
        if (!decode_text(s, u)) return false;
        for (char32_t c : u) if (!is_space(c)) return false;
        return true;
    }

    static std::string trim_and_tail(std::string_view s) {
        std::u32string u;
        if (!decode_text(s, u)) return {};
        size_t start = 0, end = u.size();
        while (start < end && is_space(u[start])) ++start;
        while (end > start && is_space(u[end - 1])) --end;
        if (start == end) return {};
        if (end - start > limit) start = end - limit;
        return encode(std::u32string_view(u).substr(start, end - start));
    }

    static std::string build_context(std::string_view message) {
        std::u32string u;
        if (!decode_text(message, u)) return {};
        while (!u.empty() && is_trailing_punct(u.back())) u.pop_back();
        if (u.empty()) return {};
        size_t start = u.size();
        while (start > 0 && !is_sentence_break(u[start - 1])) --start;
        while (start < u.size() && is_space(u[start])) ++start;
        if (start >= u.size()) return {};
        return encode(std::u32string_view(u).substr(start)) + "，";
    }

public:
    void forget() {
        snapshot_ = {};
        has_sent_ = false;
        sent_text_.clear();
        sent_doc_.clear();
        cached_context_.clear();
    }

    void observe(std::string_view doc, std::string_view before, std::string_view after,
                 bool own_deletion, Clock::time_point now = Clock::now()) {
        if (snapshot_.valid && snapshot_.doc == doc && !own_deletion &&
            before.empty() && after.empty() && all_whitespace(snapshot_.after)) {
            auto text = trim_and_tail(snapshot_.before);
            if (!text.empty()) {
                sent_text_ = std::move(text);
                sent_doc_.assign(doc);
                sent_at_ = now;
                has_sent_ = true;
                cached_context_ = build_context(sent_text_);
            }
        }
        if (has_sent_ && sent_doc_ != doc) {
            has_sent_ = false;
            sent_text_.clear();
            sent_doc_.clear();
            cached_context_.clear();
        }
        snapshot_ = {true, std::string(doc), std::string(before), std::string(after)};
    }

    std::string_view generation_context(Clock::time_point now = Clock::now()) const {
        if (!has_sent_ || !snapshot_.valid || sent_doc_ != snapshot_.doc) return {};
        if (now - sent_at_ >= lifetime) return {};
        return cached_context_;
    }
};

} // namespace vime
