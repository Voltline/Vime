#pragma once
#include "dictionary.hpp"
#include "json.hpp"
#include <optional>

namespace vime::calculation {
// An expression is at most 128 characters. Exact numerator/denominator
// arithmetic keeps repeated divisions and decimal sums independent of the
// host floating-point environment. Round only the displayed answer.
struct Number {
    std::string n, d = "1";
    bool negative = false;

    static std::string trim(std::string digits) {
        auto i = digits.find_first_not_of('0');
        return i == digits.npos ? "0" : digits.substr(i);
    }
    static bool smaller(const std::string &a, const std::string &b) {
        return a.size() != b.size() ? a.size() < b.size() : a < b;
    }
    static std::string sum(std::string a, const std::string &b, bool subtract = false) {
        if (a.size() < b.size()) a.insert(0, b.size() - a.size(), '0');
        int carry = 0;
        for (size_t i = 0; i < a.size(); ++i) {
            char &digit = a[a.size() - i - 1];
            int term = i < b.size() ? b[b.size() - i - 1] - '0' : 0;
            int v = digit - '0' + carry + (subtract ? -term : term);
            carry = v < 0 ? -1 : v / 10;
            digit = char('0' + v - 10 * carry);
        }
        if (carry) a.insert(a.begin(), '1');
        return trim(a);
    }
    static std::string product(const std::string &a, const std::string &b) {
        std::string digits(a.size() + b.size(), '0');
        for (size_t i = a.size(); i-- > 0;) {
            int carry = 0;
            for (size_t j = b.size(); j-- > 0;) {
                int v = (a[i] - '0') * (b[j] - '0') + digits[i+j+1] - '0' + carry;
                digits[i+j+1] = char('0' + v % 10);
                carry = v / 10;
            }
            digits[i] = char('0' + carry);
        }
        return trim(digits);
    }
    void combine(Number rhs, char op) {
        if (op == '*' || op == '/') {
            if (op == '/') std::swap(rhs.n, rhs.d);
            n = product(n, rhs.n);
            d = product(d, rhs.d);
            negative ^= rhs.negative;
        } else {
            if (op == '-') rhs.negative = !rhs.negative;
            auto left = product(n, rhs.d), right = product(rhs.n, d);
            d = product(d, rhs.d);
            if (negative == rhs.negative) n = sum(left, right);
            else if (smaller(left, right)) { n = sum(right, left, true); negative = rhs.negative; }
            else n = sum(left, right, true);
        }
    }
    std::string render() const {
        std::string digits, remainder = "0";
        auto divide = [&](char digit) {
            remainder = trim(remainder + digit);
            char q = '0';
            while (!smaller(remainder, d)) { remainder = sum(remainder, d, true); ++q; }
            return q;
        };
        for (char digit : n) digits += divide(digit);
        digits = trim(digits);
        size_t significant = digits == "0" ? 0 : digits.size();
        size_t places = 0;
        while (significant < 10 && remainder != "0") {
            auto digit = divide('0');
            digits += digit;
            ++places;
            if (significant || digit != '0') ++significant;
        }
        if (divide('0') >= '5') digits = sum(digits, "1");
        if (places) {
            if (digits.size() <= places) digits.insert(0, places + 1 - digits.size(), '0');
            digits.insert(digits.size() - places, 1, '.');
            while (digits.back() == '0') digits.pop_back();
            if (digits.back() == '.') digits.pop_back();
        }
        if (negative && digits != "0") digits.insert(digits.begin(), '-');
        return digits.size() <= 80 ? digits : "";
    }
};

struct Parser {
    std::string_view input;
    bool operation = false;
    bool take(char c) {
        while (input.starts_with(' ')) input.remove_prefix(1);
        if (!input.starts_with(c)) return false;
        input.remove_prefix(1);
        return true;
    }
    std::optional<Number> unary(int depth) {
        if (depth > 16) return {};
        if (take('+')) return unary(depth + 1);
        if (take('-')) {
            auto v = unary(depth + 1);
            if (v) v->negative = !v->negative;
            return v;
        }
        std::optional<Number> value;
        if (take('(')) {
            value = expression(depth + 1);
            if (!value || !take(')')) return {};
        } else {
            size_t end = input.find_first_not_of("0123456789.");
            auto token = std::string(input.substr(0, end));
            input.remove_prefix(token.size());
            if (token.size() >= 2 && token.front() == '0' && token[1] != '.') return {};
            size_t places = 0;
            if (auto dot = token.find('.'); dot != token.npos) {
                token.erase(dot, 1);
                if (token.find('.') != token.npos) return {};
                places = token.size() - dot;
            }
            if (token.empty() || token.size() > 28) return {};
            value = Number{Number::trim(token), "1" + std::string(places, '0')};
        }
        if (take('%')) { value->d += "00"; operation = true; }
        return value;
    }
    std::optional<Number> expression(int depth, bool product = false) {
        auto value = product ? unary(depth) : expression(depth, true);
        if (!value) return {};
        for (;;) {
            char op;
            if (take(product ? '*' : '+')) op = product ? '*' : '+';
            else if (take(product ? '/' : '-')) op = product ? '/' : '-';
            else return value;
            auto term = product ? unary(depth) : expression(depth, true);
            if (!term || (op == '/' && term->n == "0")) return {};
            value->combine(std::move(*term), op);
            operation = true;
        }
    }
};

inline bool date_or_phone(std::string_view text) {
    for (char sep : {'-', '/'}) {
        auto first = text.find(sep);
        if (first == text.npos) continue;
        auto second = text.find(sep, first + 1);
        if (second == text.npos || text.find(sep, second + 1) != text.npos) continue;
        auto a = first, b = second - first - 1, c = text.size() - second - 1;
        if (!a || !b || !c || text.find_first_not_of(sep == '-' ? "0123456789-" : "0123456789/") != text.npos)
            continue;
        if ((a == 4 && b <= 2 && c <= 2) || (a <= 2 && b <= 2 && c == 4) ||
            (sep == '-' && a + b + c >= 10)) return true;
    }
    return false;
}

inline std::string fields(std::string_view before) {
    constexpr std::u32string_view symbols = U"0123456789０１２３４５６７８９+-−－＋*/×÷＊／().（）．%％=＝ ";
    constexpr std::string_view ascii = "01234567890123456789+---+*/*/*/().().%%== ";
    static_assert(symbols.size() == ascii.size());
    // Only the trailing run matters, plus one preceding scalar.
    if (before.size() > 4 * 130) {
        before.remove_prefix(before.size() - 4 * 130);
        while (!before.empty() && (uint8_t(before.front()) & 0xc0) == 0x80) before.remove_prefix(1);
    }
    std::string suffix(before.substr(before.find_last_of("\r\n") + 1));
    std::replace(suffix.begin(), suffix.end(), '\t', ' ');
    std::u32string text;
    if (!decode(suffix, text) || text.empty() || text.back() == ' ') return {};
    size_t start = text.size();
    while (start && symbols.find(text[start - 1]) != symbols.npos) --start;
    if (start == text.size() || text.size() - start > 128) return {};
    if (start && text[start] != ' ') {
        char32_t prev = text[start - 1];
        if ((prev >= 'a' && prev <= 'z') || (prev >= 'A' && prev <= 'Z')) return {};
    }
    while (text[start] == ' ') ++start;
    std::string normalized;
    for (size_t i = start; i < text.size(); ++i) normalized += ascii[symbols.find(text[i])];
    bool equal = normalized.ends_with('=');
    if (equal) normalized.pop_back();
    while (normalized.ends_with(' ')) normalized.pop_back();
    if (date_or_phone(normalized)) return {};
    Parser parser{normalized};
    auto value = parser.expression(0);
    if (!value || !parser.input.empty() || !parser.operation) return {};
    auto result = value->render();
    if (result.empty()) return {};
    auto original = encode(std::u32string_view(text).substr(start));
    auto expression = std::string(before.substr(before.size() - original.size()));
    return "\"expression\":" + quote(expression) + ",\"result\":" + quote(result)
         + ",\"equation\":" + quote(expression + (equal ? "" : "=") + result);
}
} // namespace vime::calculation
