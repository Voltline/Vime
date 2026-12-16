#pragma once
#include "android_commands.hpp"
#include "json.hpp"
#include "korean.hpp"
#include "presentation.hpp"
#include <optional>

namespace vime {
inline std::string localized_swipe(std::string_view value, int language, int preferences) {
    using Pair = std::pair<std::string_view, std::string_view>;
    static constexpr Pair chinese[] = {
        {":","："}, {";","；"}, {"(","（"}, {")","）"}, {"~","～"}, {"?","？"}, {"!","！"}, {"…","……"}
    };
    static constexpr Pair japanese[] = {
        {"-","－"}, {"/","／"}, {":","："}, {";","；"}, {"(","（"}, {")","）"}, {"~","〜"},
        {"@","＠"}, {"#","＃"}, {"?","？"}, {"!","！"}, {"·","・"}
    };
    static constexpr Pair ascii[] = {{"“","\""}, {"”","'"}, {"·","&"}, {"…","*"}};
    std::span<const Pair> table;
    if (language == 0) {
        if (!(preferences & VIME_PREF_ASCII_CHINESE)) table = chinese;
    } else if (language == 1) {
        if (!(preferences & VIME_PREF_ASCII_JAPANESE)) table = japanese;
    } else table = ascii;
    for (auto [from, to] : table) if (from == value) return std::string(to);
    return std::string(value);
}

inline std::string punctuation_mark(int language, int preferences, bool period) {
    if (language == 0) return period ? "。" : "，";
    if (language == 1) {
        if (period) return preferences & VIME_PREF_JA_PERIOD ? "．" : "。";
        return preferences & VIME_PREF_JA_COMMA ? "，" : "、";
    }
    return period ? "." : ",";
}

struct KeyLabels {
    std::optional<std::string> double_pinyin;
    std::string scheme;

    static std::string characters(std::u32string_view values) {
        std::string items;
        for (auto ch : values) add(items, quote(encode({&ch, 1})));
        return "[" + items + "]";
    }
    static void put(std::string &object, char key, const std::string &value) {
        add(object, quote({&key, 1}) + ":" + value);
    }

    std::string layout_keys(uint32_t layout, const vime_dictionary *dictionary) {
        std::string items;
        if (layout == VIME_KOREAN || layout == VIME_CHEONJIIN) {
            for (size_t i = 0; i < qwerty.size(); ++i) {
                char32_t pair[] = {korean_plain[i], korean_shift[i]};
                put(items, qwerty[i], characters({pair, 2}));
            }
            return "\"korean\":{" + items + "}";
        }
        if (layout == VIME_BOPOMOFO) {
            for (auto row : {U"ㄅㄉˇˋㄓˊ˙ㄚㄞㄢㄦ", U"ㄆㄊㄍㄐㄔㄗㄧㄛㄟㄣ", U"ㄇㄋㄎㄑㄕㄘㄨㄜㄠㄤ", U"ㄈㄌㄏㄒㄖㄙㄩㄝㄡㄥ"})
                add(items, characters(row));
            return "\"bopomofo\":[" + items + "]";
        }
        if (layout == VIME_CANGJIE || layout == VIME_QUICK || layout == VIME_WUBI) {
            constexpr std::u32string_view cangjie = U"日月金木水火土竹戈十大中一弓人心手口尸廿山女田難卜重";
            constexpr std::u32string_view wubi = U"工子又大月土王目水日口田山已火之金白木禾立女人纟言";
            const auto roots = layout == VIME_WUBI ? wubi : cangjie;
            for (size_t i = 0; i < roots.size(); ++i) put(items, char('a' + i), quote(encode(roots.substr(i, 1))));
            return "\"roots\":{" + items + "}";
        }
        if (layout == VIME_SHUANGPIN) {
            if (!double_pinyin) {
                bool semicolon = false;
                for (auto &[key, hint] : shuangpin_hints(dictionary, scheme)) {
                    put(items, key, quote(hint));
                    if (key == ';') semicolon = true;
                }
                double_pinyin = "\"hints\":{" + items + "},\"semicolon\":" + (semicolon ? "true" : "false");
            }
            return *double_pinyin;
        }
        return {};
    }

    std::string fields(int language, uint32_t layout, int preferences, const vime_dictionary *dictionary,
                       const SwipeMap &custom, bool address) {
        constexpr std::u32string_view symbols = U"1234567890-/:;()~“”@·#\u0060?!…";
        static_assert(symbols.size() == qwerty.size());
        std::string swipes, holds;
        for (size_t i = 0; i < qwerty.size(); ++i) {
            const auto found = custom.find(qwerty[i]);
            const bool overridden = found != custom.end();
            auto symbol = overridden ? found->second : encode(symbols.substr(i, 1));
            if (symbol.empty()) continue;
            if (address || !overridden || language < 2)
                symbol = localized_swipe(symbol, address ? 3 : language, preferences);
            put(swipes, qwerty[i], quote(symbol));
        }
        using Hold = std::pair<char, std::u32string_view>;
        static constexpr Hold accents[] = {
            {'a',U"àáâäæãåā"}, {'c',U"çćč"}, {'e',U"èéêëēėę"}, {'i',U"îïíīįì"}, {'l',U"ł"},
            {'n',U"ñń"}, {'o',U"ôöòóœøōõ"}, {'s',U"ßśš"}, {'u',U"ûüùúū"}, {'y',U"ÿ"}, {'z',U"žźż"}
        };
        static constexpr Hold tones[] = {
            {'a',U"āáǎà"}, {'e',U"ēéěè"}, {'i',U"īíǐì"}, {'o',U"ōóǒò"}, {'u',U"ūúǔù"}, {'v',U"üǖǘǚǜ"}
        };
        if (layout == VIME_ZH || layout == VIME_SHUANGPIN) for (auto [key, values] : tones) put(holds, key, characters(values));
        if (layout == VIME_ENGLISH) for (auto [key, values] : accents) put(holds, key, characters(values));
        return "\"swipes\":{" + swipes + "},\"holds\":{" + holds + "},\"keys\":{" + layout_keys(layout, dictionary)
            + "},\"comma\":" + quote(punctuation_mark(language, preferences, false))
            + ",\"period\":" + quote(punctuation_mark(language, preferences, true));
    }
};
} // namespace vime
