#pragma once
#include <string>
#include <string_view>
#include <unordered_set>
#include <vector>

namespace vime::pinyin {
inline const std::unordered_set<std::string_view> &mandarin_syllables() {
    static const std::unordered_set<std::string_view> table{
        "a", "ai", "an", "ang", "ao", "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biang",
        "biao", "bie", "bin", "bing", "bo", "bu", "ca", "cai", "can", "cang", "cao", "ce", "cei", "cen", "ceng", "cha",
        "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan",
        "chuang", "chui", "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo", "da", "dai", "dan",
        "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou",
        "du", "duan", "dui", "dun", "duo", "e", "ei", "en", "eng", "er", "fa", "fan", "fang", "fei", "fen", "feng",
        "fiao", "fo", "fou", "fu", "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu",
        "gua", "guai", "guan", "guang", "gui", "gun", "guo", "ha", "hai", "han", "hang", "hao", "he", "hei", "hen",
        "heng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo", "ji", "jia", "jian", "jiang",
        "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun", "ka", "kai", "kan", "kang", "kao",
        "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo", "la",
        "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling",
        "liu", "lo", "long", "lou", "lu", "luan", "lun", "luo", "lv", "lve", "ma", "mai", "man", "mang", "mao", "me",
        "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu", "na", "nai", "nan",
        "nang", "nao", "ne", "nei", "nen", "neng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong",
        "nou", "nu", "nuan", "nun", "nuo", "nv", "nve", "o", "ou", "pa", "pai", "pan", "pang", "pao", "pei", "pen",
        "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu", "qi", "qia", "qian", "qiang", "qiao",
        "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun", "ran", "rang", "rao", "re", "ren", "reng",
        "ri", "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo", "sa", "sai", "san", "sang", "sao", "se", "sen",
        "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua",
        "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui", "sun", "suo",
        "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou",
        "tu", "tuan", "tui", "tun", "tuo", "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu", "xi", "xia",
        "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan", "xue", "xun", "ya", "yan", "yang",
        "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun", "za", "zai", "zan", "zang",
        "zao", "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng",
        "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong", "zou",
        "zu", "zuan", "zui", "zun", "zuo"
    };
    return table;
}

inline const std::unordered_set<std::string_view> &mandarin_input_syllables() {
    static const std::vector<std::string> derived = [] {
        std::vector<std::string> out;
        auto has_ch_sh_zh = [](std::string_view s) {
            return s.starts_with("zh") || s.starts_with("ch") || s.starts_with("sh");
        };
        for (auto syl : mandarin_syllables()) {
            if (syl.size() >= 3 && syl.ends_with("ui"))
                out.push_back(std::string(syl.substr(0, syl.size() - 2)) + "uei");
            else if (syl.size() >= 3 && syl.ends_with("iu"))
                out.push_back(std::string(syl.substr(0, syl.size() - 2)) + "iou");
            else if (syl.size() >= 3 && syl.ends_with("un")) {
                const auto ini = has_ch_sh_zh(syl) ? syl.substr(0, 2) : syl.substr(0, 1);
                if (ini.size() + 2 == syl.size() && ini[0] != 'j' && ini[0] != 'q' &&
                    ini[0] != 'x' && ini[0] != 'y') {
                    out.push_back(std::string(ini) + "uen");
                }
            }
        }
        return out;
    }();
    static const auto table = [] {
        auto merged = mandarin_syllables();
        for (std::string_view extra : {
                 "lue", "nue", "jv", "jvan", "jve", "jvn", "qv", "qvan", "qve", "qvn",
                 "xv", "xvan", "xve", "xvn", "yv", "yvan", "yve", "yvn"
             })
            merged.insert(extra);
        for (const auto &s : derived) merged.insert(s);
        return merged;
    }();
    return table;
}
} // namespace vime::pinyin
