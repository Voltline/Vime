#pragma once
#include <cstdio>
#include <ctime>
#include <string>
#include <string_view>

namespace vime::phrase_template {

constexpr size_t maximum_pattern_length = 32;
constexpr std::string_view default_date_pattern = "yyyy-MM-dd";
constexpr std::string_view default_time_pattern = "HH:mm";

inline bool contains_variable(std::string_view text) {
    return text.find("{date") != text.npos || text.find("{time") != text.npos;
}

inline std::string format_pattern(const std::tm &tm, std::string_view pattern, bool japanese) {
    static constexpr std::string_view ja_short_days[] = {"日", "月", "火", "水", "木", "金", "土"};
    static constexpr std::string_view ja_long_days[] = {
        "日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日"};
    static constexpr std::string_view zh_short_days[] = {"周日", "周一", "周二", "周三", "周四", "周五", "周六"};
    static constexpr std::string_view zh_long_days[] = {
        "星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"};

    const int year = tm.tm_year + 1900;
    const int month = tm.tm_mon + 1;
    const int day = tm.tm_mday;
    const int hour24 = tm.tm_hour;
    const int hour12 = (hour24 % 12) ? (hour24 % 12) : 12;
    const int minute = tm.tm_min;
    const int second = tm.tm_sec;
    const int wday = (tm.tm_wday >= 0 && tm.tm_wday < 7) ? tm.tm_wday : 0;

    auto pad = [](int value, int width) {
        char buf[16];
        std::snprintf(buf, sizeof(buf), "%0*d", width, value);
        return std::string(buf);
    };

    std::string out;
    out.reserve(pattern.size() + 16);
    for (size_t i = 0; i < pattern.size();) {
        char ch = pattern[i];
        if (ch == '\'') {
            if (i + 1 < pattern.size() && pattern[i + 1] == '\'') {
                out.push_back('\'');
                i += 2;
                continue;
            }
            ++i;
            while (i < pattern.size()) {
                if (pattern[i] == '\'') {
                    if (i + 1 < pattern.size() && pattern[i + 1] == '\'') {
                        out.push_back('\'');
                        i += 2;
                    } else {
                        ++i;
                        break;
                    }
                } else {
                    out.push_back(pattern[i++]);
                }
            }
            continue;
        }
        size_t run = 1;
        while (i + run < pattern.size() && pattern[i + run] == ch) ++run;
        switch (ch) {
            case 'y':
                out += (run == 2) ? pad(year % 100, 2) : pad(year, run >= 4 ? int(run) : 1);
                break;
            case 'M':
            case 'L':
                out += (run >= 2) ? pad(month, 2) : std::to_string(month);
                break;
            case 'd':
                out += (run >= 2) ? pad(day, 2) : std::to_string(day);
                break;
            case 'H':
                out += (run >= 2) ? pad(hour24, 2) : std::to_string(hour24);
                break;
            case 'h':
                out += (run >= 2) ? pad(hour12, 2) : std::to_string(hour12);
                break;
            case 'K':
                out += (run >= 2) ? pad(hour24 % 12, 2) : std::to_string(hour24 % 12);
                break;
            case 'm':
                out += (run >= 2) ? pad(minute, 2) : std::to_string(minute);
                break;
            case 's':
                out += (run >= 2) ? pad(second, 2) : std::to_string(second);
                break;
            case 'G':
                if (japanese) out += (year >= 2019) ? "令和" : "西暦";
                else out += "公元";
                break;
            case 'E':
                if (run >= 4) out += japanese ? ja_long_days[wday] : zh_long_days[wday];
                else out += japanese ? ja_short_days[wday] : zh_short_days[wday];
                break;
            case 'a':
                if (japanese) out += (hour24 < 12) ? "午前" : "午後";
                else out += (hour24 < 12) ? "上午" : "下午";
                break;
            default:
                out.append(run, ch);
                break;
        }
        i += run;
    }
    return out;
}

inline std::string expand(std::string_view text, const std::tm &tm, bool japanese) {
    if (!contains_variable(text)) return std::string(text);
    std::string out;
    out.reserve(text.size() + 16);
    size_t pos = 0;
    while (pos < text.size()) {
        size_t open = text.find('{', pos);
        if (open == text.npos) {
            out.append(text.substr(pos));
            break;
        }
        out.append(text.substr(pos, open - pos));
        size_t close = text.find('}', open + 1);
        if (close == text.npos) {
            out.append(text.substr(open));
            break;
        }
        auto body = text.substr(open + 1, close - open - 1);
        std::string_view kind = body;
        std::string_view custom;
        bool has_custom = false;
        if (size_t colon = body.find(':'); colon != body.npos) {
            kind = body.substr(0, colon);
            custom = body.substr(colon + 1);
            has_custom = true;
        }
        bool valid_kind = (kind == "date" || kind == "time");
        bool valid_custom = !has_custom ||
            (!custom.empty() && custom.size() <= maximum_pattern_length && custom.find('{') == custom.npos);
        if (!valid_kind || !valid_custom) {
            out.push_back('{');
            pos = open + 1;
            continue;
        }
        auto pat = has_custom ? custom : (kind == "date" ? default_date_pattern : default_time_pattern);
        out += format_pattern(tm, pat, japanese);
        pos = close + 1;
    }
    return out;
}

} // namespace vime::phrase_template
