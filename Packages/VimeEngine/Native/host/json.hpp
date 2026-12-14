#pragma once
#include <string>
#include <string_view>

namespace vime {
inline std::string quote(std::string_view value) {
    std::string out = "\"";
    for (unsigned char c : value) {
        if (c < 32) {
            constexpr char digits[] = "0123456789abcdef";
            out += "\\u00";
            out += digits[c >> 4];
            out += digits[c & 15];
        } else {
            if (c == '"' || c == '\\') out += '\\';
            out += char(c);
        }
    }
    return out + '"';
}

inline void add(std::string &list, const std::string &value) {
    if (!list.empty()) list += ',';
    list += value;
}

} // namespace vime
