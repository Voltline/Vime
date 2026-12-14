#pragma once
#include <string_view>
#include <chrono>

namespace vime {
struct KanaPad {
    using Clock = std::chrono::steady_clock;
    int last = -1;
    Clock::time_point time{};
    static constexpr std::u32string_view rows[] = {
        U"あいうえお", U"かきくけこ", U"さしすせそ", U"たちつてと", U"なにぬねの",
        U"はひふへほ", U"まみむめも", U"や「ゆ」よ", U"らりるれろ", U"わをんー〜"
    };
    static constexpr std::u32string_view cycles[] = {
        U"あいうえおぁぃぅぇぉ", U"かきくけこ", U"さしすせそ", U"たちつてとっ", U"なにぬねの",
        U"はひふへほ", U"まみむめも", U"やゆよゃゅょ", U"らりるれろ", U"わをんゎー"
    };
    static constexpr std::u32string_view marks[] = {
        U"かが", U"きぎ", U"くぐ", U"けげ", U"こご", U"さざ", U"しじ", U"すず", U"せぜ", U"そぞ",
        U"ただ", U"ちぢ", U"つっづ", U"てで", U"とど", U"はばぱ", U"ひびぴ", U"ふぶぷ", U"へべぺ", U"ほぼぽ",
        U"あぁ", U"いぃ", U"うぅゔ", U"えぇ", U"おぉ", U"やゃ", U"ゆゅ", U"よょ", U"わゎ"
    };
    static constexpr std::u32string_view punctuation = U"、。？！…";
    static constexpr std::chrono::milliseconds toggle_interval{1000};
    static char32_t step(std::u32string_view cycle, char32_t current, int delta) {
        auto at = cycle.find(current);
        if (at == cycle.npos) return 0;
        return cycle[(at + cycle.size() + delta) % cycle.size()];
    }
    static char32_t next(int key, char32_t current) {
        if (key < 0 || key >= int(std::size(cycles))) return 0;
        return step(cycles[key], current, 1);
    }
    static char32_t modify(char32_t current, bool undo) {
        if (undo) {
            for (auto row : cycles) if (auto ch = step(row, current, -1)) return ch;
        } else {
            for (auto row : marks) if (auto ch = step(row, current, 1)) return ch;
        }
        return 0;
    }
    static char32_t previous(char32_t current) { return modify(current, true); }
    static char32_t modified(char32_t current) { return modify(current, false); }
};
} // namespace vime
