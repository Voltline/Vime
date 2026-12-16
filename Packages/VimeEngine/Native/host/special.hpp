#pragma once
#include <algorithm>
#include <cstdio>
#include <ctime>
#include <string>
#include <string_view>
#include <vector>

namespace vime::special {
struct Options {
    std::string date_format = "chinese"; // chinese | hyphen | slash
    std::string time_format = "colon";   // colon | chinese
    bool traditional = false;
    bool has_offset = false;
    int offset_seconds = 0;
    uint32_t fixed_date = 0; // YYYYMMDD when set explicitly by host
};

struct LocalClock {
    int year = 1970, month = 1, day = 1, hour = 0, minute = 0, second = 0, wday = 0;
};

inline int month_days(int year, int month) {
    static constexpr int days[] = {0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    const bool leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    return days[month] + (month == 2 && leap);
}

inline LocalClock add_days(LocalClock c, int delta) {
    while (delta > 0) {
        if (++c.day > month_days(c.year, c.month)) {
            c.day = 1;
            if (++c.month > 12) { ++c.year; c.month = 1; }
        }
        c.wday = (c.wday + 1) % 7;
        --delta;
    }
    while (delta < 0) {
        if (--c.day < 1) {
            if (--c.month < 1) { --c.year; c.month = 12; }
            c.day = month_days(c.year, c.month);
        }
        c.wday = (c.wday + 6) % 7;
        ++delta;
    }
    return c;
}

inline int day_of_week(int y, int m, int d) {
    // Sakamoto's algorithm: 0 = Sunday .. 6 = Saturday.
    static constexpr int t[] = {0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4};
    if (m < 3) --y;
    return (y + y / 4 - y / 100 + y / 400 + t[m - 1] + d) % 7;
}

inline LocalClock current_clock(const Options &opt) {
    std::time_t now = std::time(nullptr);
    std::tm tm{};
    if (opt.has_offset) {
        now += opt.offset_seconds;
        gmtime_r(&now, &tm);
    } else {
        localtime_r(&now, &tm);
    }
    LocalClock c{tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec, tm.tm_wday};
    if (opt.fixed_date >= 10101 && opt.fixed_date <= 99991231) {
        c.year = int(opt.fixed_date / 10000);
        c.month = int(opt.fixed_date / 100 % 100);
        c.day = int(opt.fixed_date % 100);
        c.wday = day_of_week(c.year, c.month, c.day);
    }
    return c;
}

inline std::tm current_tm(const Options &opt) {
    auto c = current_clock(opt);
    std::tm tm{};
    tm.tm_year = c.year - 1900;
    tm.tm_mon = c.month - 1;
    tm.tm_mday = c.day;
    tm.tm_hour = c.hour;
    tm.tm_min = c.minute;
    tm.tm_sec = c.second;
    tm.tm_wday = c.wday;
    return tm;
}

inline uint32_t today_yyyymmdd(const Options &opt) {
    auto c = current_clock(opt);
    return uint32_t(c.year * 10000 + c.month * 100 + c.day);
}

inline std::vector<std::string> chinese_candidates(std::string_view raw, const Options &opt) {
    std::string key;
    key.reserve(raw.size());
    for (char ch : raw) {
        if (ch == '\'') continue;
        if (ch < 'a' || ch > 'z') return {};
        key += ch;
    }
    if (key.empty()) return {};

    const auto now = current_clock(opt);
    static constexpr struct { std::string_view code; int delta; } day_triggers[] = {
        {"rq", 0}, {"riqi", 0}, {"jt", 0}, {"jintian", 0},
        {"mt", 1}, {"mingtian", 1}, {"ht", 2}, {"houtian", 2},
        {"zt", -1}, {"zuotian", -1}, {"qt", -2}, {"qiantian", -2}
    };
    for (const auto &trigger : day_triggers) {
        if (key != trigger.code) continue;
        auto d = add_days(now, trigger.delta);
        char buf[32];
        if (opt.date_format == "hyphen")
            std::snprintf(buf, sizeof(buf), "%04d-%02d-%02d", d.year, d.month, d.day);
        else if (opt.date_format == "slash")
            std::snprintf(buf, sizeof(buf), "%04d/%02d/%02d", d.year, d.month, d.day);
        else
            std::snprintf(buf, sizeof(buf), "%d年%d月%d日", d.year, d.month, d.day);
        return {buf};
    }

    if (key == "sj" || key == "shijian" || key == "xz" || key == "xianzai") {
        char buf[32];
        if (opt.time_format == "chinese")
            std::snprintf(buf, sizeof(buf), opt.traditional ? "%d時%02d分" : "%d时%02d分", now.hour, now.minute);
        else
            std::snprintf(buf, sizeof(buf), "%02d:%02d", now.hour, now.minute);
        return {buf};
    }

    static constexpr std::string_view weekdays[] = {"日", "一", "二", "三", "四", "五", "六"};
    const auto w = weekdays[size_t(now.wday % 7)];
    if (key == "xq" || key == "xingqi") return {std::string("星期") + std::string(w)};
    if (key == "zj" || key == "zhouji") return {std::string(opt.traditional ? "週" : "周") + std::string(w)};
    if (key == "nl" || key == "nongli") {
        // Verified 1900..2100 Chinese lunar calendar table (Asia/Shanghai):
        // bits 0..3 = leap month (0..12), bits 4..16 = 30-day month mask,
        // bits 17..22 = days from Gregorian Jan 1 to Chinese New Year.
        static constexpr uint32_t lunar_table[] = {
            0x3D6D28u, 0x627520u, 0x4CEA50u, 0x3964A5u, 0x5C64B0u, 0x44A9B0u, 0x315564u, 0x5656A0u,
            0x40B590u, 0x2B7522u, 0x507520u, 0x3BB256u, 0x60B250u, 0x48A4B0u, 0x332AB5u, 0x58AAD0u,
            0x4456A0u, 0x2CB692u, 0x52DA90u, 0x3FD927u, 0x64D920u, 0x4CD250u, 0x37A4D5u, 0x5CA560u,
            0x462B60u, 0x2F5B54u, 0x566D40u, 0x40EA90u, 0x2DE922u, 0x50E920u, 0x3AD266u, 0x5E52B0u,
            0x48A570u, 0x332B65u, 0x58B5A0u, 0x446D40u, 0x2EEC93u, 0x527490u, 0x3D6937u, 0x62A930u,
            0x4C52B0u, 0x34A5B6u, 0x5AAAD0u, 0x4656A0u, 0x31B554u, 0x56BA40u, 0x40B490u, 0x2BA932u,
            0x50A950u, 0x3952D7u, 0x5E5360u, 0x48AAD0u, 0x355AA5u, 0x585B20u, 0x42DA50u, 0x2FD4A3u,
            0x54D4A0u, 0x3CA958u, 0x60A970u, 0x4C5560u, 0x36AB56u, 0x5AAD50u, 0x466D20u, 0x30EA54u,
            0x56EA50u, 0x4064A0u, 0x28C973u, 0x4EA9B0u, 0x3B55A7u, 0x5E56A0u, 0x48B690u, 0x357525u,
            0x5AB520u, 0x42B250u, 0x2D64B4u, 0x52A4B0u, 0x3D4AB8u, 0x602AD0u, 0x4A56D0u, 0x36B696u,
            0x5CDA90u, 0x46D920u, 0x31D254u, 0x56D250u, 0x41A4DAu, 0x64A560u, 0x4E2B60u, 0x385B56u,
            0x5E6D50u, 0x48EA90u, 0x35E925u, 0x5AE920u, 0x44D260u, 0x2CA563u, 0x50A570u, 0x3D4D68u,
            0x6235A0u, 0x4A6D50u, 0x376C95u, 0x5C7490u, 0x466930u, 0x2F52B4u, 0x5452B0u, 0x3EA5B0u,
            0x2B55A2u, 0x4E56A0u, 0x39B557u, 0x60BA40u, 0x4AB490u, 0x33A935u, 0x58A950u, 0x4252D0u,
            0x2CAAD4u, 0x50AB50u, 0x3D5AA9u, 0x625D20u, 0x4CDA50u, 0x37D4A6u, 0x5CD4A0u, 0x46C950u,
            0x3152E4u, 0x545560u, 0x3EAB50u, 0x2B5B22u, 0x506D20u, 0x38EA56u, 0x5E7250u, 0x4864B0u,
            0x32C975u, 0x56CAB0u, 0x4255A0u, 0x2CAD63u, 0x52B690u, 0x3D752Bu, 0x62B520u, 0x4CB250u,
            0x37A4B6u, 0x5AA4B0u, 0x444AB0u, 0x2E55B5u, 0x545AD0u, 0x3EB6A0u, 0x2BB522u, 0x50D920u,
            0x3BD257u, 0x5ED250u, 0x48A550u, 0x334AD5u, 0x584B60u, 0x405B50u, 0x2CDAA3u, 0x52EC90u,
            0x3FE928u, 0x62E920u, 0x4CD260u, 0x36A566u, 0x5AA570u, 0x444D60u, 0x2E6D54u, 0x547550u,
            0x407490u, 0x28E933u, 0x4E6930u, 0x3952B7u, 0x5E52B0u, 0x46A5B0u, 0x3355A5u, 0x5856A0u,
            0x42B650u, 0x2D74A4u, 0x52B4A0u, 0x3DA958u, 0x62A950u, 0x4A52D0u, 0x34AAD6u, 0x5AAB50u,
            0x465AA0u, 0x2EBA54u, 0x54DA50u, 0x40D4A0u, 0x2BC953u, 0x4EC960u, 0x3994E7u, 0x5E5560u,
            0x48AB50u, 0x335B25u, 0x586D20u, 0x42EA50u, 0x2EE4A4u, 0x5068B0u, 0x3AC978u, 0x604AB0u,
            0x4A55B0u, 0x34AD66u, 0x5AB6A0u, 0x467520u, 0x317254u, 0x54B250u, 0x3EA8B0u, 0x2949B2u,
            0x4E4AB0u,
        };
        auto jdn = [](int y, int m, int d) {
            int a = (14 - m) / 12;
            int y2 = y + 4800 - a;
            int m2 = m + 12 * a - 3;
            return d + (153 * m2 + 2) / 5 + 365 * y2 + y2 / 4 - y2 / 100 + y2 / 400 - 32045;
        };
        if (now.year < 1900 || now.year > 2100) return {};
        const int jd = jdn(now.year, now.month, now.day);
        int ly = now.year;
        int cny = jdn(ly, 1, 1) + int((lunar_table[ly - 1900] >> 17) & 0x3Fu);
        if (jd < cny) {
            if (ly == 1900) return {};
            --ly;
            cny = jdn(ly, 1, 1) + int((lunar_table[ly - 1900] >> 17) & 0x3Fu);
        }
        int rem = jd - cny;
        const uint32_t packed = lunar_table[ly - 1900];
        const int leap_m = int(packed & 0xFu);
        const uint32_t mask = (packed >> 4) & 0x1FFFu;
        int m_idx = 0, cur_m = 1;
        bool is_leap = false;
        while (m_idx < 13) {
            int len = ((mask >> m_idx) & 1u) ? 30 : 29;
            if (rem < len) break;
            rem -= len;
            ++m_idx;
            if (leap_m > 0 && cur_m == leap_m && !is_leap) {
                is_leap = true;
            } else {
                is_leap = false;
                ++cur_m;
            }
        }
        if (cur_m < 1 || cur_m > 12 || rem < 0 || rem >= 30) return {};
        static constexpr std::string_view stems[] = {"甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸"};
        static constexpr std::string_view branches[] = {"子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥"};
        static constexpr std::string_view months_s[] = {"正", "二", "三", "四", "五", "六", "七", "八", "九", "十", "冬", "腊"};
        static constexpr std::string_view months_t[] = {"正", "二", "三", "四", "五", "六", "七", "八", "九", "十", "冬", "臘"};
        static constexpr std::string_view days[] = {
            "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
            "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
            "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"};
        const int cycle = ((ly - 1984) % 60 + 60) % 60;
        std::string out;
        out += stems[size_t(cycle % 10)];
        out += branches[size_t(cycle % 12)];
        out += "年";
        if (is_leap) out += opt.traditional ? "閏" : "闰";
        out += (opt.traditional ? months_t : months_s)[size_t(cur_m - 1)];
        out += "月";
        out += days[size_t(rem)];
        return {out};
    }
    return {};
}

inline std::vector<std::string> japanese_candidates(std::string_view reading, const Options &opt,
                                                   std::string_view raw_keys = {}) {
    if (reading.empty() && raw_keys.empty()) return {};
    std::string normalized(reading);
    if (!normalized.empty() && normalized.back() == 'n')
        normalized.replace(normalized.size() - 1, 1, "ん");
    auto ascii_digits_only = [](std::string_view s) {
        return !s.empty() && std::all_of(s.begin(), s.end(), [](unsigned char c) { return c >= '0' && c <= '9'; });
    };
    auto to_ascii_number = [](std::string_view utf8) {
        std::string out;
        for (size_t i = 0; i < utf8.size();) {
            const unsigned char c = static_cast<unsigned char>(utf8[i]);
            if (c < 0x80) {
                out.push_back(char(c));
                ++i;
            } else if (i + 2 < utf8.size() && c == 0xEF && static_cast<unsigned char>(utf8[i + 1]) == 0xBC &&
                       static_cast<unsigned char>(utf8[i + 2]) >= 0x90 && static_cast<unsigned char>(utf8[i + 2]) <= 0x99) {
                out.push_back(char('0' + (static_cast<unsigned char>(utf8[i + 2]) - 0x90)));
                i += 3;
            } else {
                return std::string{};
            }
        }
        return out;
    };
    auto utf8_hiragana = [](std::string_view utf8) {
        std::string out;
        out.reserve(utf8.size());
        for (size_t i = 0; i < utf8.size();) {
            const unsigned char c = static_cast<unsigned char>(utf8[i]);
            if (c < 0x80) { out.push_back(char(c)); ++i; continue; }
            int n = (c < 0xE0) ? 2 : (c < 0xF0) ? 3 : 4;
            if (i + size_t(n) > utf8.size()) return std::string{};
            uint32_t cp = c & (0x3F >> (n - 1));
            for (int j = 1; j < n; ++j) cp = (cp << 6) | (static_cast<unsigned char>(utf8[i + size_t(j)]) & 0x3F);
            i += size_t(n);
            if (cp >= 0xFF10 && cp <= 0xFF19) cp = '0' + (cp - 0xFF10);
            else if (cp >= 0x30A1 && cp <= 0x30F6) cp -= 0x60;
            if (cp < 0x80) out.push_back(char(cp));
            else if (cp < 0x800) {
                out.push_back(char(0xC0 | (cp >> 6)));
                out.push_back(char(0x80 | (cp & 0x3F)));
            } else if (cp < 0x10000) {
                out.push_back(char(0xE0 | (cp >> 12)));
                out.push_back(char(0x80 | ((cp >> 6) & 0x3F)));
                out.push_back(char(0x80 | (cp & 0x3F)));
            } else {
                out.push_back(char(0xF0 | (cp >> 18)));
                out.push_back(char(0x80 | ((cp >> 12) & 0x3F)));
                out.push_back(char(0x80 | ((cp >> 6) & 0x3F)));
                out.push_back(char(0x80 | (cp & 0x3F)));
            }
        }
        return out;
    };
    const auto now = current_clock(opt);
    static constexpr std::string_view jp_wdays[] = {"日", "月", "火", "水", "木", "金", "土"};
    std::vector<std::string> extra;
    auto push_extra = [&](std::string s) {
        if (!s.empty() && std::find(extra.begin(), extra.end(), s) == extra.end())
            extra.push_back(std::move(s));
    };

    if (normalized == "いま") {
        char buf1[16], buf2[32];
        std::snprintf(buf1, sizeof(buf1), "%d:%02d", now.hour, now.minute);
        std::snprintf(buf2, sizeof(buf2), "%d時%d分", now.hour, now.minute);
        return {buf1, buf2};
    }
    static constexpr struct { std::string_view reading; int delta; } rel_days[] = {
        {"きょう", 0}, {"ほんじつ", 0}, {"あした", 1}, {"あす", 1}, {"みょうにち", 1},
        {"あさって", 2}, {"きのう", -1}, {"さくじつ", -1}, {"おととい", -2}
    };
    for (const auto &entry : rel_days) {
        if (normalized != entry.reading) continue;
        const auto d = add_days(now, entry.delta);
        char slash[24];
        std::snprintf(slash, sizeof(slash), "%04d/%02d/%02d", d.year, d.month, d.day);
        const std::string jp = std::to_string(d.year) + "年" + std::to_string(d.month) + "月" +
                               std::to_string(d.day) + "日";
        const std::string mdw = std::to_string(d.month) + "月" + std::to_string(d.day) + "日(" +
                                std::string(jp_wdays[size_t(d.wday % 7)]) + ")";
        std::vector<std::string> out{slash, jp, mdw};
        const int ymd = d.year * 10000 + d.month * 100 + d.day;
        auto push_era = [&](std::string_view era, int base_year) {
            const std::string yr = d.year == base_year ? "元年" : std::to_string(d.year - base_year + 1) + "年";
            out.push_back(std::string(era) + yr + std::to_string(d.month) + "月" + std::to_string(d.day) + "日");
        };
        if (ymd >= 20190501) push_era("令和", 2019);
        else if (ymd >= 19890108) push_era("平成", 1989);
        else if (ymd >= 19261225) push_era("昭和", 1926);
        return out;
    }
    if (normalized == "ことし" || normalized == "きょねん" || normalized == "らいねん") {
        const int year = now.year + (normalized == "ことし" ? 0 : normalized == "きょねん" ? -1 : 1);
        std::vector<std::string> out{std::to_string(year) + "年"};
        auto push_era = [&](std::string_view era, int base_year) {
            out.emplace_back(std::string(era) + (year == base_year ? "元年" : std::to_string(year - base_year + 1) + "年"));
        };
        if (year >= 2019) push_era("令和", 2019);
        else if (year >= 1989) push_era("平成", 1989);
        else if (year >= 1926) push_era("昭和", 1926);
        return out;
    }

    // 1. Calendar: Wareki <-> Seireki and M/D weekday.
    const std::string hira = utf8_hiragana(normalized);
    if (!hira.empty()) {
        if (hira == "めいじがんねん") push_extra("1868年");
        else if (hira == "たいしょうがんねん") push_extra("1912年");
        else if (hira == "しょうわがんねん") push_extra("1926年");
        else if (hira == "へいせいがんねん") push_extra("1989年");
        else if (hira == "れいわがんねん") push_extra("2019年");
        else if (hira.ends_with("ねん")) {
            std::string_view body(hira);
            body.remove_suffix(6); // "ねん"
            auto parse_1_or_2 = [&](std::string_view s, int &val) {
                if (s.empty() || s.size() > 2 || !ascii_digits_only(s)) return false;
                val = 0;
                for (char c : s) val = val * 10 + (c - '0');
                return val > 0;
            };
            static constexpr struct { std::string_view pfx; int base; } eras[] = {
                {"れいわ", 2018}, {"へいせい", 1988}, {"しょうわ", 1925},
                {"たいしょう", 1911}, {"めいじ", 1867}
            };
            int n = 0;
            for (const auto &e : eras) {
                if (body.starts_with(e.pfx) && parse_1_or_2(body.substr(e.pfx.size()), n)) {
                    push_extra(std::to_string(e.base + n) + "年");
                    break;
                }
            }
            if (body.size() == 4 && ascii_digits_only(body)) {
                int y = 0;
                for (char c : body) y = y * 10 + (c - '0');
                if (y == 2019) { push_extra("令和元年"); push_extra("平成31年"); }
                else if (y >= 2020 && y <= 2099) push_extra("令和" + std::to_string(y - 2018) + "年");
                else if (y == 1989) { push_extra("平成元年"); push_extra("昭和64年"); }
                else if (y >= 1990 && y <= 2018) push_extra("平成" + std::to_string(y - 1988) + "年");
                else if (y == 1926) { push_extra("昭和元年"); push_extra("大正15年"); }
                else if (y >= 1927 && y <= 1988) push_extra("昭和" + std::to_string(y - 1925) + "年");
                else if (y == 1912) { push_extra("大正元年"); push_extra("明治45年"); }
                else if (y >= 1913 && y <= 1925) push_extra("大正" + std::to_string(y - 1911) + "年");
                else if (y == 1868) { push_extra("明治元年"); push_extra("慶應4年"); }
                else if (y >= 1869 && y <= 1911) push_extra("明治" + std::to_string(y - 1867) + "年");
            }
        }
    }
    const std::string_view target = !raw_keys.empty() ? raw_keys : std::string_view(normalized);
    if (auto slash = target.find('/'); slash != target.npos && slash > 0 && slash + 1 < target.size()) {
        auto ms = target.substr(0, slash), ds = target.substr(slash + 1);
        if (ms.size() <= 2 && ds.size() <= 2 && ascii_digits_only(ms) && ascii_digits_only(ds)) {
            int m = 0, d = 0;
            for (char c : ms) m = m * 10 + (c - '0');
            for (char c : ds) d = d * 10 + (c - '0');
            if (m >= 1 && m <= 12 && d >= 1 && d <= month_days(now.year, m)) {
                push_extra(std::to_string(m) + "月" + std::to_string(d) + "日(" +
                           std::string(jp_wdays[size_t(day_of_week(now.year, m, d) % 7)]) + ")");
            }
        }
    }

    // 2. TimeExpression (3/4 ASCII digits) & CommaSeparatedNumber (>3 integer digits).
    const std::string num_str = ascii_digits_only(target) ? std::string(target) : to_ascii_number(reading);
    if (num_str.size() == 3 && ascii_digits_only(num_str)) {
        int h = num_str[0] - '0';
        int m = (num_str[1] - '0') * 10 + (num_str[2] - '0');
        if (m >= 0 && m <= 59) {
            char buf[16];
            std::snprintf(buf, sizeof(buf), "%d:%02d", h, m);
            push_extra(buf);
        }
    } else if (num_str.size() == 4 && ascii_digits_only(num_str)) {
        int h = (num_str[0] - '0') * 10 + (num_str[1] - '0');
        int m = (num_str[2] - '0') * 10 + (num_str[3] - '0');
        if (h >= 0 && h <= 24 && m >= 0 && m <= 59) {
            char buf[16];
            std::snprintf(buf, sizeof(buf), "%02d:%02d", h, m);
            push_extra(buf);
        }
    }
    if (!target.empty()) {
        std::string_view body = target;
        bool neg = false;
        if (body.front() == '-') { neg = true; body.remove_prefix(1); }
        auto dot = body.find('.');
        auto int_part = body.substr(0, dot);
        auto frac_part = dot == body.npos ? std::string_view{} : body.substr(dot + 1);
        if (int_part.size() > 3 && int_part.size() <= 24 && ascii_digits_only(int_part) &&
            (dot == body.npos || (!frac_part.empty() && frac_part.find('.') == frac_part.npos && ascii_digits_only(frac_part)))) {
            std::string formatted;
            if (neg) formatted.push_back('-');
            for (size_t i = 0; i < int_part.size(); ++i) {
                if (i && (int_part.size() - i) % 3 == 0) formatted.push_back(',');
                formatted.push_back(int_part[i]);
            }
            if (dot != body.npos) {
                formatted.push_back('.');
                formatted.append(frac_part);
            }
            push_extra(std::move(formatted));
        }
    }

    // 3. Unicode (u+XXXX / U+XXXX / uXXXX / UXXXX).
    if (!raw_keys.empty() && std::all_of(raw_keys.begin(), raw_keys.end(),
                                         [](unsigned char c) { return c >= 0x20 && c < 0x7F; })) {
        if (raw_keys.front() == 'u' || raw_keys.front() == 'U') {
            const bool has_plus = raw_keys.size() >= 2 && raw_keys[1] == '+';
            auto hex = raw_keys.substr(has_plus ? 2 : 1);
            if (!hex.empty() && (has_plus || hex.size() >= 4) && hex.size() <= 6) {
                uint32_t cp = 0;
                bool ok = true;
                for (char ch : hex) {
                    int v = -1;
                    if (ch >= '0' && ch <= '9') v = ch - '0';
                    else if (ch >= 'a' && ch <= 'f') v = 10 + (ch - 'a');
                    else if (ch >= 'A' && ch <= 'F') v = 10 + (ch - 'A');
                    else { ok = false; break; }
                    cp = (cp << 4) | uint32_t(v);
                }
                if (ok && cp >= 0x20 && !(cp >= 0x7F && cp <= 0x9F) &&
                    !(cp >= 0xD800 && cp <= 0xDFFF) && cp <= 0x10FFFF) {
                    std::string ch;
                    if (cp < 0x80) ch.push_back(char(cp));
                    else if (cp < 0x800) {
                        ch.push_back(char(0xC0 | (cp >> 6)));
                        ch.push_back(char(0x80 | (cp & 0x3F)));
                    } else if (cp < 0x10000) {
                        ch.push_back(char(0xE0 | (cp >> 12)));
                        ch.push_back(char(0x80 | ((cp >> 6) & 0x3F)));
                        ch.push_back(char(0x80 | (cp & 0x3F)));
                    } else {
                        ch.push_back(char(0xF0 | (cp >> 18)));
                        ch.push_back(char(0x80 | ((cp >> 12) & 0x3F)));
                        ch.push_back(char(0x80 | ((cp >> 6) & 0x3F)));
                        ch.push_back(char(0x80 | (cp & 0x3F)));
                    }
                    push_extra(std::move(ch));
                }
            }
        }
        // 4. EmailAddress (@domain completion).
        if (auto at = raw_keys.rfind('@'); at != raw_keys.npos) {
            auto local = raw_keys.substr(0, at);
            auto domain_prefix = raw_keys.substr(at);
            const bool valid_local = std::all_of(local.begin(), local.end(), [](unsigned char c) {
                return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                       (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-' || c == '+';
            });
            if (valid_local) {
                static constexpr std::string_view domains[] = {
                    "@gmail.com", "@icloud.com", "@yahoo.co.jp", "@au.com", "@docomo.ne.jp",
                    "@excite.co.jp", "@ezweb.ne.jp", "@googlemail.com", "@hotmail.co.jp", "@hotmail.com",
                    "@i.softbank.jp", "@live.jp", "@me.com", "@mineo.jp", "@nifty.com",
                    "@outlook.com", "@outlook.jp", "@softbank.ne.jp", "@yahoo.ne.jp", "@ybb.ne.jp",
                    "@ymobile.ne.jp"
                };
                for (auto dom : domains) {
                    if (dom.starts_with(domain_prefix))
                        push_extra(std::string(local) + std::string(dom));
                }
            }
        }
    }
    return extra;
}
} // namespace vime::special
