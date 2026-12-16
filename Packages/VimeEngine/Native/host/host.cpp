#include <vime/host.h>
#include "dictionary.hpp"
#include "rank.hpp"
#include "caret.hpp"
#include "chinese.hpp"
#include "kana.hpp"
#include "keyboard.hpp"
#include "deletion.hpp"
#include "interchange.hpp"
#include "management.hpp"
#include "catalog_data.hpp"
#include "calculation.hpp"
#include "presentation.hpp"
#include "android_commands.hpp"
#include "japanese.hpp"
#include "special.hpp"
#include "syllables.hpp"
#include "template.hpp"
#include "katakana_english.hpp"
#include "false_friends.hpp"
#include "exclusions.hpp"
#include "korean_next.hpp"
#include "radical.hpp"
#include "sent_message.hpp"
#include "next_words.hpp"
#include <charconv>
#include <map>
#include <chrono>
#include <cstdio>
#include <optional>
#include <unordered_map>
#include <utility>

namespace {
using namespace vime;
using Session = std::unique_ptr<vime_session, decltype(&vime_session_destroy)>;
constexpr uint32_t layouts[] = {VIME_ZH, VIME_NINE_KEY, VIME_SHUANGPIN, VIME_BOPOMOFO,
                                VIME_CANGJIE, VIME_QUICK, VIME_WUBI, VIME_JYUTPING};
constexpr std::string_view names[] = {"chinese", "japanese", "korean", "english"};

bool ideograph(char32_t c) {
    return (c >= 0x3400 && c <= 0x4dbf) || (c >= 0x4e00 && c <= 0x9fff) ||
           (c >= 0xf900 && c <= 0xfaff) || (c >= 0x20000 && c <= 0x2ee5f) ||
           (c >= 0x2f800 && c <= 0x2fa1f) || (c >= 0x30000 && c <= 0x3347f) || c == 0x3007;
}

bool has_extended_cjk(std::string_view utf8) {
    std::u32string chars;
    if (!decode(utf8, chars)) return false;
    for (char32_t c : chars) {
        if ((c >= 0x3400 && c <= 0x4dbf) || (c >= 0xf900 && c <= 0xfaff) ||
            (c >= 0x20000 && c <= 0x2a6df) || (c >= 0x2a700 && c <= 0x2b73f) ||
            (c >= 0x2b740 && c <= 0x2b81f) || (c >= 0x2b820 && c <= 0x2ceaf) ||
            (c >= 0x2ceb0 && c <= 0x2ebef) || (c >= 0x2ebf0 && c <= 0x2ee5f) ||
            (c >= 0x2f800 && c <= 0x2fa1f) || (c >= 0x30000 && c <= 0x3134f) ||
            (c >= 0x31350 && c <= 0x323af) || (c >= 0x323b0 && c <= 0x3347f))
            return true;
    }
    return false;
}

bool positive_id(std::string_view text, uint64_t &out) {
    if (text.empty()) return false;
    auto end = text.data() + text.size();
    auto parsed = std::from_chars(text.data(), end, out);
    return parsed.ec == std::errc{} && parsed.ptr == end && out;
}

struct Edits {
    std::string items, fields;
    bool boundary = false;
    void insert(std::string_view text) {
        if (!text.empty() && !(text.size() == 1 && ((text[0] >= 'a' && text[0] <= 'z') ||
            (text[0] >= 'A' && text[0] <= 'Z')))) boundary = true;
        if (!text.empty()) add(items, "{\"insert\":" + quote(text) + "}");
    }
    void remove(size_t count) {
        if (count) add(items, "{\"delete\":" + std::to_string(count) + "}");
    }
    void direct(vime_session *s) {
        vime_edit edit{};
        if (vime_take_edit(s, &edit) == VIME_OK) {
            // English replacement prefixes contain ASCII word characters.
            remove(std::string_view(edit.replace_before).size());
            insert(edit.insert);
        }
    }
};
}

struct vime_host {
    std::unique_ptr<vime_dictionary, decltype(&vime_dictionary_close)> dict{nullptr, vime_dictionary_close};
    std::unique_ptr<vime_store, decltype(&vime_store_close)> store{nullptr, vime_store_close};
    std::string store_path;
    vime::NextWordMemory next_words;
    Session session{nullptr, vime_session_destroy};
    int language = 0, chinese = 0, korean = 0;
    uint32_t layout = VIME_ZH;
    bool traditional = false, live = false, private_input = true;
    bool english_overlay = false;
    bool suppress_english = false;
    int preferences = VIME_PREF_TRADITIONAL_LAYOUTS;
    bool expanded = false;
    uint32_t applied_options = 0;
    std::string applied_scheme;

    vime_status apply_scheme() {
        if (layout != VIME_SHUANGPIN || composing() || labels.scheme == applied_scheme) return VIME_OK;
        auto status = vime_set_shuangpin(session.get(), labels.scheme.c_str());
        if (status == VIME_OK) applied_scheme = labels.scheme;
        return status;
    }

    vime_status set_scheme(std::string_view name) {
        if (!has_scheme(dict.get(), name)) return VIME_UNSUPPORTED;
        // Android asks for labels before startInput clears the previous
        // field's commit receipt. The new key map must already be visible.
        if (labels.scheme != name) labels.double_pinyin.reset();
        labels.scheme = name;
        return receipt ? VIME_OK : apply_scheme();
    }

    int script_bit(int code) const {
        return code == 3 || code == 4 || code == 5 || code == 7
            ? VIME_PREF_TRADITIONAL_LAYOUTS : VIME_PREF_TRADITIONAL;
    }

    uint32_t script(int code) const {
        const bool trad_table = (code == 4 || code == 5 || code == 7);
        if (!(preferences & script_bit(code))) return trad_table ? VIME_SIMPLIFIED : VIME_ORIGINAL;
        if (code == 4 || code == 5) return VIME_ORIGINAL;
        if (code == 7) return VIME_HONG_KONG;
        if (code == 3) return VIME_TAIWAN;
        return (preferences & VIME_PREF_TAIWAN) ? VIME_TAIWAN : VIME_TRADITIONAL;
    }

    uint32_t suggestion_script(int code) const {
        if (!(preferences & script_bit(code))) return code == 7 ? VIME_SIMPLIFIED : VIME_ORIGINAL;
        if (code == 7) return VIME_HONG_KONG;
        if (code == 3) return VIME_TAIWAN;
        if (code == 4 || code == 5) return VIME_TRADITIONAL;
        return (preferences & VIME_PREF_TAIWAN) ? VIME_TAIWAN : VIME_TRADITIONAL;
    }

    uint32_t options(uint32_t target) const {
        uint32_t flags = 0;
        if (target == VIME_KOREAN && (preferences & VIME_PREF_KOREAN_ONLY))
            flags |= VIME_KOREAN_ONLY;
        if (target == VIME_ROMAJI) {
            flags |= VIME_MIXED_ENGLISH;
            if (preferences & VIME_PREF_PINYIN_KANJI) flags |= VIME_PINYIN_KANJI;
        } else if (chinese_layout(target)) {
            flags |= VIME_HOLD_PREFIX;
            if (target == VIME_NINE_KEY || target == VIME_SHUANGPIN || target == VIME_JYUTPING)
                flags |= VIME_DISPLAY_READING;
            if (target == VIME_NINE_KEY || target == VIME_BOPOMOFO || target == VIME_SHUANGPIN)
                flags |= VIME_INITIALS;
            if (target == VIME_SHUANGPIN) flags |= VIME_MIXED_ENGLISH;
            if (target == VIME_ZH) {
                flags |= VIME_INITIALS | VIME_MIXED_ENGLISH;
                if (preferences & VIME_PREF_RETROFLEX) flags |= VIME_FUZZY_RETROFLEX;
                if (preferences & VIME_PREF_NASAL) flags |= VIME_FUZZY_NASAL;
                if (preferences & VIME_PREF_INITIALS) flags |= VIME_FUZZY_INITIALS;
                // Typos are always corrected; the setting only shows the spelling.
                flags |= VIME_SPELLING;
            }
        }
        return flags;
    }

    // Never invalidate a commit receipt just because a setting changed.
    // Only replace phonetic options before starting the next reading.
    vime_status prepare() {
        auto update = apply_scheme();
        if (update != VIME_OK) return update;
        const auto flags = options(layout);
        if (flags == applied_options || composing()) return VIME_OK;
        auto status = vime_set_options(session.get(), flags);
        if (status == VIME_OK) applied_options = flags;
        return status;
    }

    vime_status configure(int bits) {
        if (bits < 0 || bits >= (VIME_PREF_NO_RADICAL << 1)) return VIME_INVALID_ARGUMENT;
        const uint32_t prev_script = active() == 0 ? script(chinese) : uint32_t(VIME_ORIGINAL);
        const int changed_bits = preferences ^ bits;
        preferences = bits;
        if (!(bits & VIME_PREF_SUGGESTIONS)) {
            next_suggestions.clear();
            chinese_tail.clear();
            suggestion_revision = 0;
            suggestions_blocked_for_anchor = false;
        }
        live = bits & VIME_PREF_LIVE;
        if (tail.active() && traditional != bool(bits & script_bit(chinese))) {
            tail.revision = refresh_candidates(session.get());
            grid_count = 0;
        }
        traditional = bits & script_bit(chinese);
        // A preference change can move a displayed index without any keystroke.
        constexpr int overlays = VIME_PREF_NO_RADICAL | VIME_PREF_KATAKANA |
                                 VIME_PREF_REGION_CN | VIME_PREF_NO_JA_NUMBERS | VIME_PREF_PINYIN_KANJI;
        if ((changed_bits & overlays) && !tail.active() && composing()) {
            const bool freeze_ja_highlight = active() == 1 && highlighted &&
                !(changed_bits & ~(VIME_PREF_KATAKANA | VIME_PREF_PINYIN_KANJI | VIME_PREF_LIVE));
            if (!freeze_ja_highlight) {
                if (active() == 1 && (changed_bits & VIME_PREF_PINYIN_KANJI)) {
                    if (!(bits & VIME_PREF_PINYIN_KANJI)) pinyin_letters_latched = false;
                    const auto next_opts = options(layout);
                    if (update_live_options(session.get(), next_opts) == VIME_OK) applied_options = next_opts;
                } else {
                    refresh_candidates(session.get());
                }
                grid_count = 0;
                highlighted.reset();
            }
        }
        if (active() == 0) {
            const uint32_t next_script = script(chinese);
            if (next_script != prev_script && composing()) {
                grid_count = 0;
                highlighted.reset();
            }
            return vime_set_script(session.get(), next_script);
        }
        return VIME_OK;
    }
    std::optional<uint32_t> highlighted;
    std::string response;
    KanaPad pad;
    KeyLabels labels;
    bool in_field = false;
    Deletion deletion;
    NumericTail tail;
    Calibration calibration;
    special::Options special_options;
    bool explicit_date = false;
    bool learning_suppressed = false;
    std::string left_context;
    // Separate from model input: local selections can precede the editor's next snapshot.
    std::string chinese_tail;
    KatakanaEnglishTable katakana_english;
    PinyinFalseFriendsTable false_friends;
    RadicalTable radical_table;
    SentMessage sent_message;
    ExclusionList learning_exclusions;
    ExclusionList prediction_blocklist_zh;
    ExclusionList prediction_blocklist_ja;
    ExclusionList prediction_blocklist_ko;
    KoreanNext korean_next;
    std::vector<std::string> next_suggestions;
    // Japanese suggestions that replace the end of the committed text: the
    // whole word -> the committed tail it replaces.
    std::map<std::string, std::string> suggestion_replaces;
    uint64_t suggestion_revision = 0;
    bool suggestions_blocked_for_anchor = false;
    struct LeadingColumn {
        std::string base_input, anchor, picked, applied_input;
        std::vector<std::string> exact, corrections;
        void clear() { *this = {}; }
    } leading;
    struct KatakanaRank {
        uint64_t pending_revision = 0;
        uint32_t core_count = 0;
        std::string pending_text;
        uint64_t applied_revision = 0;
        size_t applied_pos = 0;
        std::string applied_text;
        void clear() { *this = {}; }
        void clear_pending() { pending_revision = 0; core_count = 0; pending_text.clear(); }
    } katakana_rank;
    bool calibration_loaded = false;

    static bool ends_with_ascii_letter(std::string_view text) {
        if (text.empty()) return false;
        unsigned char c = static_cast<unsigned char>(text.back());
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
    }

    static bool weak_katakana_lead(uint32_t flags, std::string_view text) {
        return (flags & VIME_LITERAL) != 0 || ends_with_ascii_letter(text);
    }

    vime_status finish_rank(uint64_t revision, const int32_t *costs, uint32_t count) {
        if (katakana_rank.pending_revision == revision && katakana_rank.core_count > 0 &&
            count == katakana_rank.core_count + 1) {
            const uint32_t core = katakana_rank.core_count;
            const int32_t overlay_cost = costs[core];
            std::string text = std::move(katakana_rank.pending_text);
            katakana_rank.clear_pending();
            auto status = vime_rank_finish(session.get(), revision, costs, core);
            if (status == VIME_OK) {
                size_t better = 0;
                for (uint32_t i = 0; i < core; ++i) {
                    if (costs[i] <= overlay_cost) ++better;
                }
                katakana_rank.applied_revision = candidate_revision(session.get());
                katakana_rank.applied_pos = better;
                katakana_rank.applied_text = std::move(text);
            }
            return status;
        }
        katakana_rank.clear();
        return vime_rank_finish(session.get(), revision, costs, count);
    }

    void load_resources(std::string_view dict_path) {
        auto slash = dict_path.find_last_of("/\\");
        if (slash == dict_path.npos) return;
        std::string dir(dict_path.substr(0, slash));
        katakana_english.load_file(dir + "/KatakanaEnglish.tsv");
        false_friends.load_file(dir + "/PinyinFalseFriends.tsv");
        if (!radical_table.load_file(dir + "/vime_radical.dict.yaml"))
            radical_table.load_file(dir + "/radical_pinyin.dict.yaml");
        learning_exclusions.load_file(dir + "/LearningExclusions.bin");
        prediction_blocklist_zh.load_file(dir + "/PredictionBlocklist.bin");
        prediction_blocklist_ja.load_file(dir + "/PredictionBlocklistJapanese.bin");
        korean_next.load_file(dir + "/KoreanLexicon.bin");
        prediction_blocklist_ko.load_file(dir + "/PredictionBlocklistKorean.bin");
    }

    static std::string hiragana_of(std::string_view text) {
        std::u32string chars;
        if (!decode(text, chars)) return std::string(text);
        for (auto &c : chars) if (c >= U'ァ' && c <= U'ヶ') c -= 0x60;
        return encode(chars);
    }

    void attach_session_filter(vime_session *target) {
        if (!target) return;
        set_personal_filter(target, [this](std::string_view text, uint32_t flags, bool prefix_match) {
            if ((flags & VIME_LEARNED) && learning_excluded(text)) return false;
            if (prefix_match && (prediction_blocked(text) || learning_excluded(text))) return false;
            return true;
        });
    }

    bool prediction_blocked(std::string_view text) const {
        if (text.empty()) return false;
        switch (active()) {
            case 0: return prediction_blocklist_zh.matches(text) ||
                           (dict && prediction_blocklist_zh.matches(convert_script(dict.get(), text, VIME_SIMPLIFIED)));
            case 1: return prediction_blocklist_ja.matches(text);
            case 2: return prediction_blocklist_ko.matches(text);
            default: return false;
        }
    }

    bool learning_excluded_zh(std::string_view text) const {
        if (text.empty()) return false;
        return learning_exclusions.matches(text) ||
               (dict && learning_exclusions.matches(convert_script(dict.get(), text, VIME_SIMPLIFIED)));
    }

    bool learning_excluded(std::string_view text) const {
        return !text.empty() && (preferences & VIME_PREF_REGION_CN) &&
               (active() == 0 ? learning_excluded_zh(text) : learning_exclusions.matches(text));
    }

    bool suggestion_blocked(std::string_view candidate, std::string_view tail_ctx) const {
        if (candidate.empty() || hidden(candidate)) return true;
        if (prediction_blocked(candidate) || learning_excluded(candidate)) return true;
        if (!tail_ctx.empty()) {
            if (prediction_blocked(tail_ctx) || learning_excluded(tail_ctx)) return true;
            std::string joined(tail_ctx);
            joined += candidate;
            if (prediction_blocked(joined) || learning_excluded(joined)) return true;
        }
        return false;
    }

    // Up to eight scalars, even if the editor sent a whole document.
    static double now_seconds() {
        return std::chrono::duration<double>(std::chrono::system_clock::now().time_since_epoch()).count();
    }

    /// The current sentence: up to 64 characters after the last line break
    /// or sentence end, without leading spaces (VimeLanguageModel.sentenceContext).
    static std::string sentence_context(std::string_view input) {
        size_t i = input.size();
        for (unsigned n = 0; i && n < 64; ++n) {
            --i;
            while (i && (static_cast<unsigned char>(input[i]) & 0xc0) == 0x80) --i;
        }
        input.remove_prefix(i);
        for (std::string_view end : {"\n", "\r", "\u3002", "\uff0e", "\uff01", "\uff1f", "!", "?"}) {
            const auto at = input.rfind(end);
            if (at != input.npos) input.remove_prefix(at + end.size());
        }
        while (!input.empty() && (input.front() == ' ' || input.front() == '\t')) input.remove_prefix(1);
        if (input.starts_with("\u3000")) input.remove_prefix(3);
        return std::string(input);
    }

    static std::string context_tail(std::string_view input) {
        size_t i = input.size();
        for (unsigned n = 0; i && n < 8; ++n) {
            --i;
            while (i && (static_cast<unsigned char>(input[i]) & 0xc0) == 0x80) --i;
        }
        input.remove_prefix(i);
        const auto line = input.find_last_of("\r\n\t");
        if (line != input.npos) input.remove_prefix(line + 1);
        return std::string(input);
    }

    void refine_chinese_suggestions(std::string_view anchor, uint32_t out_script) {
        // Match only complete anchors, within the last uninterrupted run of Han characters.
        if (chinese_tail.size() <= anchor.size()) return;
        std::u32string chars;
        if (!decode(chinese_tail, chars)) return;
        const auto start = std::find_if_not(chars.rbegin(), chars.rend(), ideograph).base();
        std::u32string_view suffix(start, chars.end());
        std::vector<std::string> matches;
        struct RefineCollect {
            const vime_dictionary *dict;
            uint32_t out_script;
            std::vector<std::string> &matches;
        } rctx{dict.get(), out_script, matches};
        auto collect = [](void *raw, const char *word, const char *, uint32_t cost) {
            // language_pack.py uses 1000 * log(10^8) for a frequency of one or unknown.
            if (cost >= 18421 || !word || !*word) return;
            auto &c = *static_cast<RefineCollect *>(raw);
            c.matches.push_back(c.out_script != VIME_ORIGINAL ? convert_script(c.dict, word, c.out_script)
                                                             : std::string(word));
        };
        const uint32_t lookup_lang = layout == VIME_JYUTPING ? uint32_t(VIME_JYUTPING) : uint32_t(VIME_ZH);
        const uint32_t lookup_script = layout == VIME_JYUTPING ? uint32_t(VIME_TRADITIONAL) : uint32_t(VIME_SIMPLIFIED);
        while (!suffix.empty()) {
            const auto prefix = encode(suffix);
            if (prefix.size() <= anchor.size()) return;
            const auto lookup_prefix = out_script != VIME_ORIGINAL ? convert_script(dict.get(), prefix, lookup_script)
                                                                   : prefix;
            vime_lookup(dict.get(), lookup_lang, lookup_prefix.c_str(), 1, 8, collect, &rctx);
            if (!matches.empty()) break;
            suffix.remove_prefix(1);
        }
        // Promote just one agreement between the longest matching phrase and the
        // last word. For 我 + 想 this favors 要 over the phrase-only continuation 我.
        auto &out = next_suggestions;
        for (const auto &word : matches) {
            if (suggestion_blocked(word, chinese_tail)) continue;
            auto hit = std::find(out.begin(), out.end(), word);
            if (hit == out.end()) continue;
            std::rotate(out.begin(), hit, hit + 1);
            return;
        }
        // A phrase-only continuation may fill an empty slot, never displace a word.
        if (out.size() < 8) {
            for (const auto &word : matches) {
                if (suggestion_blocked(word, chinese_tail)) continue;
                out.push_back(word);
                break;
            }
        }
    }

    void refresh_suggestions(std::string_view anchor) {
        next_suggestions.clear();
        suggestion_replaces.clear();
        suggestion_revision = 0;
        suggestions_blocked_for_anchor = false;
        if (private_input || !(preferences & VIME_PREF_SUGGESTIONS) || composing() || ui_language() == 3 || anchor.empty()) return;
        std::string combined = active() == 0 ? chinese_tail : context_tail(left_context);
        combined += anchor;
        const auto tail_ctx = context_tail(combined);
        if (active() == 0) chinese_tail = tail_ctx;
        if (prediction_blocked(anchor) || prediction_blocked(tail_ctx) ||
            learning_excluded(anchor) || learning_excluded(tail_ctx)) {
            suggestions_blocked_for_anchor = true;
            return;
        }
        const uint32_t out_script = active() == 0 ? suggestion_script(chinese) : uint32_t(VIME_ORIGINAL);
        std::string key = active() == 0 && layout == VIME_JYUTPING
            ? convert_script(dict.get(), anchor, VIME_TRADITIONAL)
            : (out_script != VIME_ORIGINAL ? convert_script(dict.get(), anchor, VIME_SIMPLIFIED)
                                           : std::string(anchor));
        std::u32string key_u;
        const size_t ctx_prefix_len = (active() == 0 && layout != VIME_JYUTPING && out_script != VIME_ORIGINAL &&
                                       decode(key, key_u)) ? key_u.size() : 0;
        struct Collect {
            const vime_host *host;
            std::string_view tail_ctx;
            std::vector<std::string> &out;
            uint32_t out_script;
            const std::string &ctx_key;
            size_t ctx_prefix_len;
        } ctx{this, tail_ctx, next_suggestions, out_script, key, ctx_prefix_len};
        auto accept = [](void *raw, const char *word, const char *, uint32_t) {
            auto &c = *static_cast<Collect *>(raw);
            if (!word || !*word || c.out.size() >= 8) return;
            std::string converted;
            if (c.out_script != VIME_ORIGINAL) {
                if (c.ctx_prefix_len > 0) {
                    std::u32string word_u, pair_u;
                    const auto pair_conv = convert_script(c.host->dict.get(), (c.ctx_key + word).c_str(), c.out_script);
                    if (decode(word, word_u) && decode(pair_conv, pair_u) &&
                        pair_u.size() == c.ctx_prefix_len + word_u.size()) {
                        converted = encode(std::u32string_view(pair_u).substr(c.ctx_prefix_len));
                    }
                }
                if (converted.empty()) converted = convert_script(c.host->dict.get(), word, c.out_script);
            } else {
                converted.assign(word);
            }
            if (converted.empty() || c.host->suggestion_blocked(converted, c.tail_ctx)) return;
            if (std::find(c.out.begin(), c.out.end(), converted) == c.out.end()) c.out.emplace_back(std::move(converted));
        };
        if (active() == 1) {
            // Next words and longer words over the committed tail (azooKey's
            // replacement predictions), in one order by cost.
            struct Scored { std::string text, replaces; uint32_t cost; };
            std::vector<Scored> pool;
            vime_japanese_next(dict.get(), key.c_str(), 16, [](void *raw, const char *word, const char *, uint32_t cost) {
                if (word && *word) static_cast<std::vector<Scored> *>(raw)->push_back({word, "", cost});
            }, &pool);
            vime_japanese_extend(dict.get(), key.c_str(), 4, [](void *raw, const char *word, const char *tail, uint32_t cost) {
                if (word && *word && tail && *tail) static_cast<std::vector<Scored> *>(raw)->push_back({word, tail, cost});
            }, &pool);
            std::stable_sort(pool.begin(), pool.end(), [](const Scored &a, const Scored &b) { return a.cost < b.cost; });
            for (const auto &item : pool) {
                const auto before = next_suggestions.size();
                accept(&ctx, item.text.c_str(), "", item.cost);
                if (next_suggestions.size() > before && !item.replaces.empty())
                    suggestion_replaces[item.text] = item.replaces;
            }
        } else if (active() == 0) {
            const uint32_t lookup_lang = layout == VIME_JYUTPING ? uint32_t(VIME_JYUTPING) : uint32_t(VIME_ZH);
            vime_lookup(dict.get(), lookup_lang, key.c_str(), 1, 16, accept, &ctx);
            if (next_suggestions.empty() && layout == VIME_JYUTPING) {
                const auto hk_key = convert_script(dict.get(), key, VIME_HONG_KONG);
                if (!hk_key.empty() && hk_key != key)
                    vime_lookup(dict.get(), VIME_JYUTPING, hk_key.c_str(), 1, 16, accept, &ctx);
                if (next_suggestions.empty() && anchor != key && anchor != hk_key)
                    vime_lookup(dict.get(), VIME_JYUTPING, std::string(anchor).c_str(), 1, 16, accept, &ctx);
                if (next_suggestions.empty()) {
                    std::u32string chars;
                    if (decode(key, chars) && chars.size() > 1) {
                        auto tail = encode(std::u32string_view(chars).substr(chars.size() - 1));
                        vime_lookup(dict.get(), VIME_JYUTPING, tail.c_str(), 1, 16, accept, &ctx);
                    }
                }
            }
            refine_chinese_suggestions(anchor, out_script);
        }
        if (active() == 2) {
            korean_next.visit(anchor, [&](const std::string &word) { accept(&ctx, word.c_str(), "", 0); });
        }
        suggestion_revision = new_candidate_revision();
    }

    void sync_date(vime_session *target, uint32_t target_layout) {
        if (!target || (target_layout != VIME_ROMAJI && target_layout != VIME_JA)) return;
        const uint32_t date = explicit_date ? special_options.fixed_date : special::today_yyyymmdd(special_options);
        if (date) vime_set_date(target, date);
    }

    bool open_chinese_pinyin(const vime_session *s, std::string &chosen_prefix, std::string &open_ascii) const {
        chosen_prefix.clear();
        open_ascii.clear();
        std::string_view pre(vime_preedit(s));
        size_t pos = 0;
        while (pos < pre.size() && static_cast<unsigned char>(pre[pos]) >= 0x80) ++pos;
        chosen_prefix.assign(pre.substr(0, pos));
        if (chosen_prefix.empty()) {
            open_ascii = vime_chinese_keys(s);
        } else {
            for (char ch : pre.substr(pos)) if (ch != ' ') open_ascii += ch;
        }
        return pinyin::lower_pinyin(open_ascii);
    }

    // Full pinyin shows its syllables apart, as the old session did. The
    // gaps exist only in the frame; vime_preedit() keeps the letters.
    std::vector<uint32_t> pinyin_gaps() const {
        if (active() != 0 || (layout != VIME_ZH && layout != VIME_BOPOMOFO) || tail.active() || !composing())
            return {};
        if (std::string raw_u; is_radical_lookup(raw_u)) return {};
        uint32_t found[64];
        const auto count = std::min<uint32_t>(vime_syllable_breaks(session.get(), found, 64), 64);
        return {found, found + count};
    }

    static std::string spaced(std::string_view text, const std::vector<uint32_t> &gaps) {
        std::string out;
        size_t next = 0;
        uint32_t unit = 0;
        for (size_t i = 0; i < text.size();) {
            for (; next < gaps.size() && gaps[next] == unit; ++next) out += "\xE2\x80\x86"; // U+2006
            const auto lead = static_cast<unsigned char>(text[i]);
            const size_t width = lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4;
            out.append(text.substr(i, width));
            unit += width == 4 ? 2 : 1;
            i += width;
        }
        return out;
    }

    bool caret_at_end(const vime_session *s) const {
        return vime_caret(s) == utf16_length(vime_preedit(s));
    }

    bool is_radical_lookup(std::string &raw_u) const {
        raw_u.clear();
        auto *s = session.get();
        if (layout != VIME_ZH || !composing() || tail.active()) return false;
        std::string chosen, open_ascii;
        if (!open_chinese_pinyin(s, chosen, open_ascii) || !chosen.empty() || open_ascii.empty() || open_ascii[0] != 'u')
            return false;
        raw_u = std::move(open_ascii);
        return true;
    }

    void refresh_leading() {
        auto *s = session.get();
        std::string raw_u;
        if (layout != VIME_ZH || !composing() || tail.active() || !caret_at_end(s) || is_radical_lookup(raw_u)) {
            leading.clear();
            return;
        }
        std::string chosen, open_ascii;
        if (!open_chinese_pinyin(s, chosen, open_ascii)) {
            leading.clear();
            return;
        }
        if (!leading.applied_input.empty() && chosen.empty() && open_ascii == leading.applied_input) return;
        leading.clear();
        leading.base_input = open_ascii;
        leading.exact = pinyin::exact_leading(leading.base_input);
        const auto spaced_preedit = spaced(std::string(vime_preedit(s)), pinyin_gaps());
        auto natural = spaced_preedit.size() >= chosen.size()
            ? pinyin::first_preedit_syllable(std::string_view(spaced_preedit).substr(chosen.size()))
            : std::string{};
        if (!natural.empty() && std::find(leading.exact.begin(), leading.exact.end(), natural) != leading.exact.end())
            leading.anchor = natural;
        else if (!leading.exact.empty())
            leading.anchor = leading.exact.front();
        if (!leading.anchor.empty())
            leading.corrections = pinyin::corrected_leading(leading.anchor, leading.exact, 4);
    }

    struct DisplayItem {
        bool overlay = false;
        uint32_t native_index = 0;
        std::string text;
        std::string reading;
        uint32_t consumed = 0;
        uint32_t flags = 0;
        std::string hint;
        std::string note;
        std::string ruby;
        std::string orig_reading;
        std::string sugg_reading;
        bool is_emoji = false;
        std::optional<JapaneseCorrectionMeta> corr_meta{};
        std::string genuine{};
        bool is_sentence = false;
        bool generated = false;
    };

    struct SentenceCorrectionOverlay {
        uint64_t base_revision = 0;
        std::string text;
        std::string genuine;
        std::string reading;
        bool leads = false;
    };
    mutable std::optional<SentenceCorrectionOverlay> sentence_overlay;
    // Sentences the client's model generated from the typed keys, best first;
    // only the first can lead, and not over a leading sentence correction.
    mutable std::vector<SentenceCorrectionOverlay> generated_overlays;

    /// Moves both model overlays onto a refreshed candidate revision.
    uint64_t refresh_keeping_overlays(vime_session *s) {
        const uint64_t old_rev = candidate_revision(s);
        const uint64_t next_rev = refresh_candidates(s);
        if (sentence_overlay && sentence_overlay->base_revision == old_rev) sentence_overlay->base_revision = next_rev;
        for (auto &item : generated_overlays)
            if (item.base_revision == old_rev) item.base_revision = next_rev;
        return next_rev;
    }

    std::vector<std::string> special_candidates() const {
        auto *s = session.get();
        if (!composing() || tail.active()) return {};
        auto opt = special_options;
        opt.traditional = traditional;
        if (layout == VIME_ZH && caret_at_end(s)) {
            std::string chosen, open_ascii;
            // After chosen words too (我 then jintian), as the old session.
            if (!open_chinese_pinyin(s, chosen, open_ascii)) return {};
            return special::chinese_candidates(open_ascii, opt);
        }
        if ((layout == VIME_ROMAJI || layout == VIME_JA) && !japanese_raw_keys(s).empty())
            return special::japanese_candidates(vime_preedit(s), opt, japanese_raw_keys(s));
        return {};
    }

    static bool is_malformed_japanese_surface(std::string_view text, std::string_view reading) {
        std::u32string chars, rdg;
        if (!decode(text, chars) || chars.empty()) return false;
        decode(reading, rdg);
        auto has_comb = [](const std::u32string &u) {
            return std::any_of(u.begin(), u.end(), [](char32_t c) { return c == 0x3099 || c == 0x309A; });
        };
        if (has_comb(chars) && !has_comb(rdg)) return true;
        auto is_small_hira = [](char32_t c) {
            return std::u32string_view(U"ぁぃぅぇぉゃゅょゎ").find(c) != std::u32string_view::npos;
        };
        auto is_small_kata = [](char32_t c) {
            return std::u32string_view(U"ァィゥェォャュョヮ").find(c) != std::u32string_view::npos;
        };
        auto is_hira = [](char32_t c) { return c >= U'ぁ' && c <= U'ゖ'; };
        auto is_kata = [](char32_t c) { return c >= U'ァ' && c <= U'ヺ'; };
        auto is_kanji = [](char32_t c) { return (c >= 0x4E00 && c <= 0x9FFF) || c == U'々'; };
        for (size_t i = 1; i < chars.size(); ++i) {
            const char32_t c = chars[i], prev = chars[i - 1];
            const bool sh = is_small_hira(c), sk = is_small_kata(c);
            if (!sh && !sk) continue;
            if (is_kanji(prev)) return true;
            if (sh ? is_kata(prev) : is_hira(prev)) return true;
        }
        auto is_kanji_digit = [](char32_t c) {
            return std::u32string_view(U"〇零一二三四五六七八九").find(c) != std::u32string_view::npos;
        };
        auto is_arabic_digit = [](char32_t c) {
            return (c >= U'0' && c <= U'9') || (c >= U'０' && c <= U'９');
        };
        bool run_kanji = false, run_arabic = false;
        for (size_t i = 0; i <= chars.size(); ++i) {
            const char32_t c = i < chars.size() ? chars[i] : U' ';
            const bool kd = is_kanji_digit(c), ad = is_arabic_digit(c);
            if (kd || ad) {
                run_kanji |= kd;
                run_arabic |= ad;
            } else {
                if (run_kanji && run_arabic) return true;
                run_kanji = run_arabic = false;
            }
        }
        return false;
    }
    /// Hiragana as katakana; anything else unchanged.
    static std::string katakana_of(std::string_view text) {
        std::u32string chars;
        if (!decode(text, chars)) return std::string(text);
        for (auto &c : chars) if (c >= U'ぁ' && c <= U'ゖ') c += 0x60;
        return encode(chars);
    }

    /// The kana written as typed: hiragana, or katakana in katakana mode.
    std::string typed_kana(std::string_view reading) const {
        return katakana_mode ? katakana_of(reading) : std::string(reading);
    }

    /// The system's text replacements and contact names, held in memory
    /// only: the client sends them each time the keyboard appears.
    struct SystemLexicon {
        std::unordered_map<std::string, std::vector<std::string>> replacements, contacts, shortcuts;
        bool empty() const { return replacements.empty() && contacts.empty() && shortcuts.empty(); }
    } system_lexicon;

    /// The skin tone last chosen for each emoji, base form to toned form.
    std::unordered_map<std::string, std::string> emoji_tones;

    /// Lines of `kind TAB key TAB text`: r for a Chinese replacement spelled
    /// in letters, c for a contact name by its pinyin, j for a Japanese
    /// replacement by its kana.
    vime_status set_system_lexicon(std::string_view text) {
        SystemLexicon next;
        while (!text.empty()) {
            auto end = text.find('\n');
            auto line = text.substr(0, end);
            text = end == text.npos ? std::string_view{} : text.substr(end + 1);
            auto first = line.find('\t');
            auto second = first == line.npos ? line.npos : line.find('\t', first + 1);
            if (second == line.npos || first != 1) continue;
            std::string key(line.substr(2, second - 2)), value(line.substr(second + 1));
            if (key.empty() || value.empty()) continue;
            auto *map = line[0] == 'r' ? &next.replacements : line[0] == 'c' ? &next.contacts :
                        line[0] == 'j' ? &next.shortcuts : nullptr;
            if (!map) continue;
            if (line[0] == 'j') key = katakana_of(key);
            auto &list = (*map)[key];
            if (std::find(list.begin(), list.end(), value) == list.end()) list.push_back(std::move(value));
        }
        system_lexicon = std::move(next);
        return VIME_OK;
    }

    /// The pinyin letters of the whole open Chinese input, which the
    /// system lexicon is keyed by; empty when there is none.
    std::string open_letters(const vime_session *s) const {
        if (active() != 0 || !caret_at_end(s)) return {};
        if (layout == VIME_ZH) {
            std::string chosen, open, letters;
            if (!open_chinese_pinyin(s, chosen, open)) return {};
            for (char c : open) {
                if (c >= 'a' && c <= 'z') letters.push_back(c);
                else if (c != '\'') return {};
            }
            return letters;
        }
        if (layout != VIME_SHUANGPIN) return {};
        // 双拼 keys spell the pinyin of a candidate that reads them all.
        std::u32string keys;
        decode(vime_chinese_keys(s), keys);
        const uint32_t count = vime_candidate_count(s);
        for (uint32_t i = 0; i < std::min(count, 8u); ++i) {
            vime_candidate c{};
            if (vime_candidate_at(s, i, &c) != VIME_OK) break;
            if (c.consumed != keys.size() || !c.reading) continue;
            if (vime_candidate_flags(s, c.revision, i) & (VIME_INITIALS | VIME_SPELLING | VIME_FUZZY | VIME_COMPLETION))
                continue;
            std::string letters;
            for (const char *p = c.reading; *p; ++p) if (*p >= 'a' && *p <= 'z') letters.push_back(*p);
            return letters;
        }
        return {};
    }

    std::vector<DisplayItem> build_display(uint32_t max_items, uint64_t &revision) const {
        std::vector<DisplayItem> items;
        if (tail.active() || !max_items) return items;
        auto *s = session.get();
        std::string raw_u;
        if (is_radical_lookup(raw_u)) {
            revision = candidate_revision(s);
            if (!(preferences & VIME_PREF_NO_RADICAL) && raw_u.size() >= 2 && !radical_table.empty()) {
                const uint32_t out_script = script(chinese);
                auto drawable = [](std::string_view utf8) {
                    std::u32string chars;
                    if (!decode(utf8, chars) || chars.empty()) return false;
                    for (char32_t cp : chars) {
                        if ((cp >= 0x2E80 && cp <= 0x2FFF) || (cp >= 0xE000 && cp <= 0xF8FF) || cp >= 0x2A700)
                            return false;
                    }
                    return true;
                };
                const size_t scan_cap = max_items > 60 ? 320 : 48;
                const size_t out_cap = max_items > 60 ? 256 : 32;
                for (auto &hanzi : radical_table.lookup(std::string_view(raw_u).substr(1),
                                                         std::min<size_t>(scan_cap, size_t(max_items) * 2))) {
                    if (out_script != VIME_ORIGINAL) hanzi = convert_script(dict.get(), hanzi, out_script);
                    if (!drawable(hanzi) ||
                        std::any_of(items.begin(), items.end(), [&](const DisplayItem &it) { return it.text == hanzi; }))
                        continue;
                    auto [_, rd] = selection_reading(s, hanzi);
                    items.push_back({true, 0, std::move(hanzi), rd, 0, VIME_LITERAL, "", std::move(rd), ""});
                    if (items.size() >= std::min<size_t>(out_cap, max_items)) break;
                }
                std::stable_partition(items.begin(), items.end(),
                                      [](const DisplayItem &it) { return !it.reading.empty(); });
            }
            std::string literal;
            for (char ch : raw_u) if (ch != '\'') literal.push_back(ch);
            if (!literal.empty()) {
                const size_t pos = std::min<size_t>(1, items.size());
                items.insert(items.begin() + pos, {true, 0, std::move(literal), "", 0, VIME_LITERAL, "", "", ""});
            }
            if (items.size() > max_items) items.resize(max_items);
            return items;
        }
        if (std::string wubi_py; is_wubi_reverse_lookup(wubi_py)) {
            revision = candidate_revision(s);
            if (!wubi_py.empty()) {
                vime_session *raw_py = nullptr;
                if (vime_session_create(dict.get(), VIME_ZH, &raw_py) == VIME_OK) {
                    Session py(raw_py, vime_session_destroy);
                    vime_set_options(py.get(), options(VIME_ZH) & ~(VIME_MIXED_ENGLISH | VIME_HOLD_PREFIX | VIME_SPELLING));
                    const uint32_t out_script = script(chinese);
                    if (vime_type(py.get(), wubi_py.data(), wubi_py.size()) == VIME_OK) {
                        const uint32_t py_total = vime_candidate_count(py.get());
                        for (uint32_t i = 0; i < py_total && items.size() < max_items; ++i) {
                            vime_candidate c{};
                            if (vime_candidate_at(py.get(), i, &c) != VIME_OK) break;
                            if (c.consumed != wubi_py.size()) continue;
                            const auto py_flags = vime_candidate_flags(py.get(), c.revision, i);
                            std::string surface = out_script != VIME_ORIGINAL
                                ? convert_script(dict.get(), c.text, out_script)
                                : std::string(c.text);
                            if (surface.empty()) surface = c.text;
                            if ((py_flags & (VIME_COMPLETION | VIME_SPELLING)) &&
                                (prediction_blocked(c.text) || learning_excluded(c.text) ||
                                 prediction_blocked(surface) || learning_excluded(surface)))
                                continue;
                            if (std::any_of(items.begin(), items.end(), [&](const DisplayItem &it) {
                                    return it.text == surface;
                                }))
                                continue;
                            std::string wubi_code;
                            auto pick_wubi = [](void *ctx, const char *, const char *reading, uint32_t) {
                                auto &best = *static_cast<std::string *>(ctx);
                                if (!reading || !*reading) return;
                                std::string_view r(reading);
                                if (best.empty() || r.size() > best.size()) best.assign(r);
                            };
                            vime_lookup(dict.get(), VIME_WUBI, c.text, 0, 8, pick_wubi, &wubi_code);
                            if (wubi_code.empty() && surface != c.text)
                                vime_lookup(dict.get(), VIME_WUBI, surface.c_str(), 0, 8, pick_wubi, &wubi_code);
                            items.push_back({true, 0, std::move(surface), wubi_code, uint32_t(wubi_py.size() + 1),
                                             VIME_LITERAL, wubi_code, wubi_code, ""});
                        }
                    }
                }
            }
            return items;
        }
        const uint32_t native_total = vime_candidate_count(s);
        const uint32_t quick_open = layout == VIME_QUICK && active() == 0 ? uint32_t(chinese_open_keys(s)) : 0u;
        const bool shape_charset = active() == 0 && (layout == VIME_CANGJIE || layout == VIME_QUICK || layout == VIME_WUBI);
        const auto tm = special::current_tm(special_options);
        const bool is_ja = active() == 1;
        const bool use_hints = is_ja && (preferences & VIME_PREF_KATAKANA) && !katakana_english.empty();
        items.reserve(std::min<uint32_t>(native_total, max_items) + 8);
        std::vector<DisplayItem> ext_fallback;
        for (uint32_t index = 0; index < native_total && items.size() < max_items + 8; ++index) {
            vime_candidate c{};
            if (vime_candidate_at(s, index, &c) != VIME_OK) break;
            revision = c.revision;
            auto flags = vime_candidate_flags(s, revision, index);
            if (layout == VIME_QUICK && active() == 0 && quick_open >= 2 && caret_at_end(s)) {
                const bool multi_word = c.reading && std::string_view(c.reading).find(' ') != std::string_view::npos;
                const bool user_entry = (flags & (VIME_LEARNED | VIME_REGISTERED | VIME_SHORTCUT)) != 0;
                if (quick_open > 2) {
                    if (!user_entry && (c.consumed != quick_open || multi_word)) continue;
                } else if (c.consumed == 2 && multi_word && !user_entry) {
                    continue;
                }
            }
            const bool ja_pinyin_prefix = is_ja && (flags & VIME_PINYIN_KANJI) &&
                                          c.consumed < japanese_input_keys(s);
            if (((flags & (VIME_COMPLETION | VIME_SPELLING | VIME_PARTICLE)) || ja_pinyin_prefix) &&
                (prediction_blocked(c.text) || learning_excluded(c.text)))
                continue;
            if (is_ja && !(flags & (VIME_REGISTERED | VIME_SHORTCUT | VIME_LITERAL)) &&
                is_malformed_japanese_surface(c.text, vime_preedit(s)))
                continue;
            if ((flags & VIME_LEARNED) && !(flags & VIME_LITERAL) && learning_excluded(c.text) &&
                std::string_view(c.text) != vime_preedit(s)) {
                bool static_entry = false;
                if (active() == 0 || active() == 2) {
                    vime_lookup(dict.get(), active() == 2 ? uint32_t(VIME_KOREAN) : uint32_t(VIME_ZH),
                                c.text, 0, 1,
                                [](void *ctx, const char *, const char *, uint32_t) {
                                    *static_cast<bool *>(ctx) = true;
                                },
                                &static_entry);
                }
                if (!static_entry) continue;
            }
            std::string text(c.text);
            if ((flags & (VIME_REGISTERED | VIME_SHORTCUT)) && phrase_template::contains_variable(text))
                text = phrase_template::expand(text, tm, is_ja);
            if (is_ja && katakana_mode && (flags & VIME_SPELLING) && c.reading && text == c.reading)
                text = katakana_of(text);
            std::string hint, note, ruby, orig_rdg, sugg_rdg;
            std::optional<JapaneseCorrectionMeta> corr_meta;
            if (use_hints) {
                auto h = katakana_english.hint(text);
                if (!h.empty()) { hint.assign(h); note.assign(h); }
            }
            if ((flags & VIME_PINYIN_KANJI) && c.reading && *c.reading) ruby.assign(c.reading);
            const PinyinFalseFriendsTable::Entry *ff = (is_ja && (flags & VIME_PINYIN_KANJI) && !false_friends.empty())
                ? false_friends.find(text) : nullptr;
            if (ff) {
                ruby.clear();
                const auto hira = hiragana_of(c.reading ? c.reading : "");
                note = hira.empty() ? ("日语义：" + ff->meaning) : (hira + " · 日语义：" + ff->meaning);
            } else if (is_ja && (flags & VIME_SPELLING)) {
                orig_rdg = hiragana_of(vime_preedit(s));
                sugg_rdg = hiragana_of(c.reading ? c.reading : "");
                if (const auto *cm = japanese_correction_meta(s, sugg_rdg)) corr_meta = *cm;
                if (note.empty() && !sugg_rdg.empty()) note = sugg_rdg + " · 建议";
            } else if (is_ja && note.empty()) {
                if (flags & VIME_CALENDAR) note = "格式转换";
                else if (flags & (VIME_REGISTERED | VIME_SHORTCUT)) note = "用户词典";
                else if (flags & VIME_LITERAL) {
                    std::u32string dec, raw_u32;
                    decode(japanese_all_raw_keys(s), raw_u32);
                    if (decode(text, dec) && !dec.empty()) {
                        const bool all_hw_kata_or_digit = std::all_of(dec.begin(), dec.end(), [](char32_t cp) {
                            return (cp >= 0xFF65 && cp <= 0xFF9F) || (cp >= '0' && cp <= '9');
                        });
                        const bool has_hw_kata = std::any_of(dec.begin(), dec.end(), [](char32_t cp) {
                            return cp >= 0xFF65 && cp <= 0xFF9F;
                        });
                        if (has_hw_kata && all_hw_kata_or_digit) {
                            note = "半角片假名";
                        } else if (std::any_of(dec.begin(), dec.end(), [](char32_t cp) {
                                       return (cp >= 0xFF01 && cp <= 0xFF5E) || cp == 0x3000;
                                   }) &&
                                   !(std::all_of(dec.begin(), dec.end(), japanese_digit) && dec == raw_u32)) {
                            note = "全角英数字";
                        }
                        if (!note.empty() && c.consumed > 0 && c.consumed < japanese_input_keys(s))
                            note += " · 部分转换";
                    }
                }
            }
            std::string genuine;
            bool is_sentence = false;
            if (active() == 0) chinese_candidate_detail(s, index, genuine, is_sentence);
            DisplayItem entry{false, index, std::move(text), c.reading, c.consumed, flags,
                              std::move(hint), std::move(note), std::move(ruby),
                              std::move(orig_rdg), std::move(sugg_rdg), false, std::move(corr_meta),
                              std::move(genuine), is_sentence};
            if (shape_charset && !(flags & (VIME_LEARNED | VIME_REGISTERED | VIME_SHORTCUT)) &&
                has_extended_cjk(entry.text)) {
                if (ext_fallback.size() < max_items) ext_fallback.push_back(std::move(entry));
                continue;
            }
            items.push_back(std::move(entry));
            if (ff && !ff->equivalent_surface.empty() &&
                !prediction_blocked(ff->equivalent_surface) && !learning_excluded(ff->equivalent_surface)) {
                bool dup = std::any_of(items.begin(), items.end(),
                                       [&](const DisplayItem &i) { return i.text == ff->equivalent_surface; });
                if (!dup) {
                    const auto eq_hira = hiragana_of(ff->equivalent_reading);
                    std::string eq_note = eq_hira.empty() ? "日语说法" : (eq_hira + " · 日语说法");
                    items.push_back({true, 0, ff->equivalent_surface, ff->equivalent_reading, c.consumed,
                                     VIME_PINYIN_KANJI, "", std::move(eq_note), ""});
                }
            }
        }
        if (items.empty() && !ext_fallback.empty()) items = std::move(ext_fallback);

        if (is_ja && composing()) {
            std::u32string ja_digits;
            if (decode(vime_preedit(s), ja_digits) && !ja_digits.empty() &&
                std::all_of(ja_digits.begin(), ja_digits.end(), japanese_digit)) {
                auto forms = number_forms(ja_digits);
                if (!forms.empty()) {
                    if (preferences & VIME_PREF_NO_JA_NUMBERS) {
                        std::erase_if(items, [&](const DisplayItem &it) {
                            return std::find(forms.begin(), forms.end(), it.text) != forms.end();
                        });
                    } else {
                        auto pos_it = std::find_if(items.begin(), items.end(), [&](const DisplayItem &it) {
                            return it.text == forms[0];
                        });
                        if (pos_it != items.end() && items.size() > 1 && pos_it > items.begin() + 1)
                            std::rotate(items.begin() + 1, pos_it, pos_it + 1);
                    }
                }
            }
        }

        if (active() == 0 && !private_input && composing() && !negative_evidence.empty()) {
            const auto fb_key = negative_feedback_key(s);
            const uint32_t open_keys = uint32_t(chinese_open_keys(s));
            if (!fb_key.empty() && open_keys > 0) {
                const auto full_end = std::find_if(items.begin(), items.end(), [&](const DisplayItem &it) {
                    return it.overlay || it.consumed != open_keys;
                });
                if (std::distance(items.begin(), full_end) >= 2) {
                    std::stable_partition(items.begin(), full_end, [&](const DisplayItem &it) {
                        if (it.flags & (VIME_REGISTERED | VIME_SHORTCUT | VIME_CALENDAR)) return true;
                        auto found = negative_evidence.find(fb_key + "\t" + it.text);
                        return found == negative_evidence.end() || found->second < 1.4;
                    });
                }
            }
        }

        auto has_text = [&](std::string_view value) {
            return std::any_of(items.begin(), items.end(), [&](const DisplayItem &item) { return item.text == value; });
        };

        if (active() == 0 && composing() && caret_at_end(s) && sentence_overlay &&
            sentence_overlay->base_revision == candidate_revision(s)) {
            const uint32_t out_script = script(chinese);
            std::string surf = out_script != VIME_ORIGINAL
                ? convert_script(dict.get(), sentence_overlay->genuine, out_script)
                : sentence_overlay->genuine;
            if (surf.empty()) surf = sentence_overlay->text;
            if (!surf.empty() &&
                !prediction_blocked(sentence_overlay->genuine) && !learning_excluded(sentence_overlay->genuine) &&
                !prediction_blocked(surf) && !learning_excluded(surf)) {
                DisplayItem ov{true, 0, surf, sentence_overlay->reading, uint32_t(chinese_open_keys(s)),
                               VIME_SPELLING, "", "", "", "", "", false, std::nullopt,
                               sentence_overlay->genuine, true};
                if (sentence_overlay->leads) {
                    std::erase_if(items, [&](const DisplayItem &it) { return it.text == surf; });
                    items.insert(items.begin(), std::move(ov));
                } else if (!has_text(surf)) {
                    items.insert(items.begin() + std::ptrdiff_t(std::min<size_t>(1, items.size())), std::move(ov));
                }
            }
        }

        if (active() == 0 && composing() && caret_at_end(s) && !generated_overlays.empty()) {
            const uint32_t out_script = script(chinese);
            const bool correction_leads = sentence_overlay && sentence_overlay->leads &&
                                          sentence_overlay->base_revision == candidate_revision(s);
            size_t next_slot = 1;
            for (const auto &item : generated_overlays) {
                if (item.base_revision != candidate_revision(s)) continue;
                std::string surf = out_script != VIME_ORIGINAL ? convert_script(dict.get(), item.genuine, out_script)
                                                               : item.genuine;
                if (surf.empty() || prediction_blocked(surf) || learning_excluded(surf)) continue;
                DisplayItem ov{true, 0, surf, "", uint32_t(chinese_open_keys(s)), VIME_SPELLING, "", "", "", "",
                               "", false, std::nullopt, item.genuine, true, true};
                if (item.leads && !correction_leads) {
                    std::erase_if(items, [&](const DisplayItem &it) { return it.text == surf; });
                    items.insert(items.begin(), std::move(ov));
                } else if (!has_text(surf)) {
                    const size_t at = std::min(next_slot++, items.size());
                    items.insert(items.begin() + std::ptrdiff_t(at), std::move(ov));
                }
            }
        }

        // Japanese KatakanaEnglish loanword overlay (e.g. taxi -> タクシー).
        if (layout == VIME_ROMAJI && (preferences & VIME_PREF_KATAKANA) && !katakana_english.empty() && composing()) {
            const auto raw = japanese_raw_keys(s);
            const auto kata = katakana_english.first_katakana(raw);
            if (!kata.empty() && !has_text(kata) && !prediction_blocked(kata) && !learning_excluded(kata)) {
                const bool romaji = KatakanaEnglishTable::is_plausible_romaji(vime_preedit(s));
                if (!romaji || raw.size() >= 4) {
                    const bool weak_lead = items.empty() || weak_katakana_lead(items[0].flags, items[0].text);
                    size_t pos = (!romaji || weak_lead) ? 0 : std::min<size_t>(3, items.size());
                    if (katakana_rank.applied_revision == revision && katakana_rank.applied_text == kata) {
                        pos = std::min<size_t>(katakana_rank.applied_pos, items.size());
                        if (pos == 0 && !items.empty() &&
                            (items[0].flags & (VIME_LEARNED | VIME_REGISTERED | VIME_SHORTCUT | VIME_CALENDAR))) {
                            pos = 1;
                        }
                    }
                    std::string hint(katakana_english.hint(kata));
                    items.insert(items.begin() + pos,
                                 DisplayItem{true, 0, std::string(kata), std::string(kata), japanese_input_keys(s),
                                             VIME_LITERAL, hint, hint, ""});
                }
            }
        }

        // Date/time/era special conversions.
        auto specials = special_candidates();
        if (!specials.empty()) {
            std::u32string pre_u32;
            const bool ja_pure_digits = is_ja && decode(vime_preedit(s), pre_u32) && !pre_u32.empty() &&
                                        std::all_of(pre_u32.begin(), pre_u32.end(), japanese_digit);
            size_t pos = ja_pure_digits ? std::min<size_t>(4, items.size()) : std::min<size_t>(1, items.size());
            const uint32_t spec_consumed = is_ja ? japanese_input_keys(s) : uint32_t(chinese_open_keys(s));
            std::string spec_note = is_ja ? "格式转换" : "";
            for (const auto &value : specials) {
                if (has_text(value)) continue;
                items.insert(items.begin() + pos++,
                             DisplayItem{true, 0, value, "", spec_consumed, VIME_CALENDAR, "", spec_note, ""});
            }
        }

        // Keep emoji available, but reserve early positions for plausible text alternatives.
        if (active() == 0 && composing() && caret_at_end(s) && !items.empty()) {
            const uint32_t key_count = uint32_t(chinese_open_keys(s));
            std::vector<std::string> emoji_list;
            auto collect_emoji = [&](std::string_view key) {
                if (key.empty() || emoji_list.size() >= 3) return;
                for (auto &sym : exact_emoji(dict.get(), key, 3)) {
                    if (emoji_list.size() >= 3) break;
                    if (hidden(sym) || has_text(sym) ||
                        std::find(emoji_list.begin(), emoji_list.end(), sym) != emoji_list.end()) continue;
                    emoji_list.push_back(std::move(sym));
                }
            };
            bool promote_first = false;
            for (size_t k = 0; k < std::min<size_t>(3, items.size()) && emoji_list.size() < 3; ++k) {
                if (!items[k].overlay && key_count && items[k].consumed == key_count &&
                    !items[k].text.empty() && static_cast<unsigned char>(items[k].text[0]) >= 0x80) {
                    collect_emoji(items[k].text);
                    constexpr auto ambiguous = VIME_INITIALS | VIME_SPELLING | VIME_FUZZY |
                                               VIME_COMPLETION | VIME_MIXED_ENGLISH;
                    if (k == 0 && !emoji_list.empty() && !(items[k].flags & ambiguous)) {
                        std::u32string word;
                        promote_first = decode(items[k].text, word) && word.size() > 1;
                    }
                }
            }
            if (emoji_list.size() < 3) collect_emoji(open_letters(s));
            for (size_t i = 0; i < emoji_list.size(); ++i) {
                // One exact lead emoji may follow three words. Keep eight words before the rest.
                const size_t pos = std::min(items.size(), i == 0 && promote_first ? 3u : 8 + i);
                // In the skin tone last chosen for it.
                if (auto toned = emoji_tones.find(emoji_list[i]); toned != emoji_tones.end()) emoji_list[i] = toned->second;
                items.insert(items.begin() + pos,
                             DisplayItem{true, 0, std::move(emoji_list[i]), "", key_count, VIME_LITERAL,
                                         "", "", "", "", "", true});
            }
        } else if (is_ja && composing() && !items.empty()) {
            const uint32_t ja_consumed = japanese_active_keys(s);
            std::string active_hira;
            if (ranged(s)) {
                const auto kr = kana_range(s);
                const auto bar = kr.find("｜");
                active_hira = hiragana_of(bar == kr.npos ? std::string_view(kr) : std::string_view(kr).substr(0, bar));
            } else {
                active_hira = hiragana_of(japanese_finalized_kana(s));
            }
            if (!active_hira.empty()) {
                std::vector<std::string> emoji_list;
                for (auto &sym : exact_emoji(dict.get(), active_hira, 6)) {
                    if (hidden(sym) || has_text(sym) ||
                        std::find(emoji_list.begin(), emoji_list.end(), sym) != emoji_list.end()) continue;
                    emoji_list.push_back(std::move(sym));
                    if (emoji_list.size() >= 6) break;
                }
                for (size_t i = 0; i < emoji_list.size(); ++i) {
                    if (auto toned = emoji_tones.find(emoji_list[i]); toned != emoji_tones.end()) emoji_list[i] = toned->second;
                    const size_t pos = std::min(items.size(), size_t(3 + i));
                    items.insert(items.begin() + pos,
                                 DisplayItem{true, 0, std::move(emoji_list[i]), "", ja_consumed, VIME_LITERAL,
                                             "", "表情", "", "", "", true});
                }
            }
        }

        // The system lexicon: replacements lead, as the user's own phrases
        // do; contact names come after the first two words.
        if (!system_lexicon.empty() && composing()) {
            const std::vector<std::string> *lead = nullptr, *names = nullptr;
            std::string key;
            if (is_ja) {
                std::string active_hira;
                if (ranged(s)) {
                    const auto kr = kana_range(s);
                    const auto bar = kr.find("｜");
                    active_hira = hiragana_of(bar == kr.npos ? std::string_view(kr) : std::string_view(kr).substr(0, bar));
                } else {
                    active_hira = hiragana_of(japanese_finalized_kana(s));
                }
                std::u32string kana;
                decode(active_hira, kana);
                if (!kana.empty() && std::none_of(kana.begin(), kana.end(), [](char32_t c) { return c < 0x80; })) {
                    key = katakana_of(active_hira);
                    if (auto found = system_lexicon.shortcuts.find(key); found != system_lexicon.shortcuts.end())
                        lead = &found->second;
                }
            } else if (key = open_letters(s); !key.empty()) {
                if (auto found = system_lexicon.replacements.find(key); found != system_lexicon.replacements.end())
                    lead = &found->second;
                if (auto found = system_lexicon.contacts.find(key); found != system_lexicon.contacts.end())
                    names = &found->second;
            }
            const uint32_t lex_consumed = is_ja ? japanese_active_keys(s) : uint32_t(chinese_open_keys(s));
            std::string lex_note = is_ja ? "用户词典" : "";
            size_t pos = 0;
            if (lead) for (const auto &text : *lead) {
                if (has_text(text)) continue;
                items.insert(items.begin() + pos++,
                             DisplayItem{true, 0, text, "", lex_consumed, VIME_SHORTCUT, "", lex_note, ""});
            }
            if (names) {
                pos = std::min(items.size(), pos + 2);
                for (const auto &name : *names) {
                    if (has_text(name)) continue;
                    items.insert(items.begin() + pos++,
                                 DisplayItem{true, 0, name, "", lex_consumed, VIME_REGISTERED, ""});
                }
            }
        }

        // Katakana mode leads with the whole input in katakana.
        if (is_ja && katakana_mode && !items.empty()) {
            uint32_t whole = 0;
            for (const auto &item : items) whole = std::max(whole, item.consumed);
            auto found = std::find_if(items.begin(), items.end(), [&](const DisplayItem &item) {
                return !item.overlay && !(item.flags & VIME_SPELLING) &&
                       item.consumed == whole && !item.reading.empty() &&
                       item.text == katakana_of(item.reading) &&
                       std::none_of(item.text.begin(), item.text.end(), [](unsigned char c) { return c < 0x80; });
            });
            if (found != items.end()) std::rotate(items.begin(), found, found + 1);
        } else if (converts_live() && !ranged(s) && !items.empty()) {
            const uint32_t total_keys = japanese_input_keys(s);
            auto found = std::find_if(items.begin(), items.end(), [&](const DisplayItem &item) {
                return is_live_candidate(item, total_keys);
            });
            if (found != items.end() && found != items.begin()) std::rotate(items.begin(), found, found + 1);
        }

        if (!revision && !items.empty()) revision = candidate_revision(s);
        if (items.size() > max_items) items.resize(max_items);
        return items;
    }
    std::string calibration_path() const { return store_path.empty() ? "" : store_path + ".touch"; }
    void prepare_calibration() {
        if (!calibration_loaded) {
            calibration.load(calibration_path());
            calibration_loaded = true;
        }
    }
    using Clock = KanaPad::Clock;
    std::optional<Clock::time_point> tap_time;
    int punctuation = -1;
    uint64_t receipt = 0, grid_revision = 0;
    uint32_t grid_count = 0;
    std::string inserted, decoder_commit, original_selection, last_reading, overlay_undo_raw;
    // A reconverted selection not yet edited, which keeps its own text first.
    bool reconverted = false;
    std::pair<std::string, std::string> selection_fallback;
    std::vector<std::pair<std::string, std::string>> held_templates;
    bool commit_matches = false;

    int apply_held_templates(std::string &str) const {
        size_t pos = 0;
        int utf16_delta = 0;
        for (const auto &[raw_tpl, exp_tpl] : held_templates) {
            if (pos <= str.size() && std::string_view(str).substr(pos).starts_with(raw_tpl)) {
                str.replace(pos, raw_tpl.size(), exp_tpl);
                utf16_delta += int(utf16_length(exp_tpl)) - int(utf16_length(raw_tpl));
                pos += exp_tpl.size();
            }
        }
        return utf16_delta;
    }
    /// Japanese types katakana: the preedit, the first candidate and Return.
    bool katakana_mode = false;
    bool pinyin_letters_latched = false;
    std::unordered_map<std::string, std::string> live_surfaces;
    std::unordered_map<std::string, double> negative_evidence;
    std::string last_zh_commit_key, last_zh_commit_text;

    static bool raw_has_internal_latin(std::string_view preedit) {
        std::u32string u;
        if (!decode(preedit, u)) return false;
        size_t end = u.size();
        while (end && ((u[end - 1] >= U'a' && u[end - 1] <= U'z') || (u[end - 1] >= U'A' && u[end - 1] <= U'Z')))
            --end;
        for (size_t i = 0; i < end; ++i)
            if (u[i] >= U'a' && u[i] <= U'z') return true;
        return false;
    }

    bool shows_pinyin_letters(const vime_session *s, const std::vector<DisplayItem> *items = nullptr) const {
        if (layout != VIME_ROMAJI || !(preferences & VIME_PREF_PINYIN_KANJI) ||
            katakana_mode || english_overlay || tail.active() || !composing() || ranged(s))
            return false;
        const auto all_raw = japanese_all_raw_keys(s);
        std::u32string raw_chars;
        if (all_raw.empty() || !decode(all_raw, raw_chars)) return false;
        for (char32_t c : raw_chars) {
            const bool ok = (c >= U'a' && c <= U'z') || c == U'ü';
            if (!ok) return false;
        }
        if (pinyin_letters_latched || raw_has_internal_latin(vime_preedit(s))) return true;
        return items && !items->empty() && ((*items)[0].flags & VIME_PINYIN_KANJI);
    }

    bool shows_mixed_english_letters(const vime_session *s) const {
        if (layout != VIME_ROMAJI || katakana_mode || english_overlay ||
            tail.active() || !composing() || ranged(s))
            return false;
        const auto all_raw = japanese_all_raw_keys(s);
        std::u32string raw_chars;
        if (all_raw.empty() || !decode(all_raw, raw_chars)) return false;
        bool has_upper = false;
        for (char32_t c : raw_chars) {
            if (c >= U'A' && c <= U'Z') {
                has_upper = true;
            } else if (!((c >= U'a' && c <= U'z') || (c >= U'0' && c <= U'9') || c == U'-' || c == U'\'')) {
                return false;
            }
        }
        return has_upper;
    }

    std::string negative_feedback_key(const vime_session *s) const {
        if (active() != 0 || !composing() || !caret_at_end(s)) return {};
        if (auto open = open_letters(s); !open.empty()) return open;
        return chinese_literal(s);
    }

    void record_negative(std::string_view key, std::string_view surface, double weight) {
        if (private_input || key.empty() || surface.empty() || weight <= 0.0 || learning_excluded(surface)) return;
        std::string composite(key);
        composite.push_back('\t');
        composite.append(surface);
        if (negative_evidence.size() >= 512 && negative_evidence.find(composite) == negative_evidence.end())
            negative_evidence.erase(negative_evidence.begin());
        negative_evidence[std::move(composite)] += weight;
    }

    void clear_negative(std::string_view key, std::string_view surface) {
        if (key.empty() || surface.empty()) return;
        std::string composite(key);
        composite.push_back('\t');
        composite.append(surface);
        negative_evidence.erase(composite);
    }
    bool composing() const { return *vime_preedit(session.get()); }
    bool converts_live() const {
        return active() == 1 && live && !katakana_mode && !english_overlay && !tail.active() &&
               !shows_pinyin_letters(session.get()) && !shows_mixed_english_letters(session.get());
    }
    static bool is_live_candidate(const DisplayItem &item, uint32_t total_keys) {
        constexpr uint32_t excluded = VIME_COMPLETION | VIME_SPELLING | VIME_CALENDAR |
                                      VIME_LITERAL | VIME_PINYIN_KANJI | VIME_PARTICLE |
                                      VIME_MIXED_ENGLISH;
        return !item.overlay && total_keys > 0 && item.consumed == total_keys && !(item.flags & excluded);
    }
    static bool ends_with_cheonjiin_dot(std::string_view text) {
        return text.ends_with("\xe3\x86\x8d") || text.ends_with("\xe3\x86\x8e");
    }
    std::string resolve_live_fallback(const vime_session *s, bool for_commit) const {
        const std::string reading = for_commit ? japanese_finalized_kana(s) : std::string(vime_preedit(s));
        if (reading.empty()) return {};
        const std::string *best_key = nullptr, *best_surface = nullptr;
        for (const auto &[k, surface] : live_surfaces) {
            if (!k.empty() && reading.starts_with(k) && (!best_key || k.size() > best_key->size())) {
                best_key = &k;
                best_surface = &surface;
            }
        }
        if (best_key) return *best_surface + reading.substr(best_key->size());
        return japanese_settled_live_prefix(s);
    }
    int active() const { return layout == VIME_ENGLISH ? 3 : language; }
    int ui_language() const { return (layout == VIME_ENGLISH || english_overlay) ? 3 : language; }

    static bool is_english_word_text(std::string_view text) {
        std::u32string chars;
        if (text.empty() || !decode(text, chars)) return false;
        for (char32_t c : chars) {
            if (c < 0x80) {
                const bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                                (c >= '0' && c <= '9') || c == '\'';
                if (!ok) return false;
            } else {
                const bool punct = (c >= 0x2000 && c <= 0x206F) || (c >= 0x3000 && c <= 0x303F) ||
                                   (c >= 0xFF00 && c <= 0xFF0F) || (c >= 0xFF1A && c <= 0xFF20) ||
                                   (c >= 0xFF3B && c <= 0xFF40) || (c >= 0xFF5B && c <= 0xFF65) ||
                                   c == 0x00A0 || c == 0x00B7;
                if (punct) return false;
            }
        }
        return true;
    }

    static std::string cangjie_display(std::string_view text) {
        constexpr std::u32string_view radicals = U"日月金木水火土竹戈十大中一弓人心手口尸廿山女田難卜重";
        std::string out;
        out.reserve(text.size() * 3);
        for (unsigned char ch : text) {
            if (ch >= 'a' && ch <= 'z') {
                auto r = radicals[ch - 'a'];
                out += encode(std::u32string_view(&r, 1));
            } else {
                out += char(ch);
            }
        }
        return out;
    }

    std::string chinese_typed_commit(vime_session *s) const {
        if (tail.active()) return tail.literal(s);
        if (layout == VIME_NINE_KEY || layout == VIME_JYUTPING) {
            // As in the old session: the reading shown (digits or tone digits),
            // without syllable spacing or separators (64426 -> nihao, nei5 hou2 -> nei5hou2).
            std::string shown = vime_preedit(s);
            std::erase(shown, ' ');
            std::erase(shown, '\'');
            return shown;
        }
        std::string out = chinese_literal(s);
        if (!held_templates.empty()) apply_held_templates(out);
        return out;
    }

    void reset() {
        vime_reset(session.get());
        clear_host_state();
    }

    void clear_host_state() {
        english_overlay = false;
        tail = {};
        leading.clear();
        katakana_rank.clear();
        highlighted.reset();
        grid_count = 0;
        expanded = false;
        tap_time.reset();
        punctuation = -1;
        pad.last = -1;
        receipt = 0;
        learning_suppressed = false;
        commit_matches = false;
        next_suggestions.clear();
        chinese_tail.clear();
        suggestion_revision = 0;
        suggestions_blocked_for_anchor = false;
        selection_fallback = {};
        last_reading.clear();
        overlay_undo_raw.clear();
        original_selection.clear();
        reconverted = false;
        held_templates.clear();
        pinyin_letters_latched = false;
        live_surfaces.clear();
        inserted.clear();
        decoder_commit.clear();
        last_zh_commit_key.clear();
        last_zh_commit_text.clear();
        sentence_overlay.reset();
        generated_overlays.clear();
    }

    void clear_post_commit_state() {
        receipt = 0;
        learning_suppressed = false;
        inserted.clear();
        decoder_commit.clear();
        last_zh_commit_key.clear();
        last_zh_commit_text.clear();
        next_suggestions.clear();
        suggestion_revision = 0;
        suggestions_blocked_for_anchor = false;
        chinese_tail.clear();
        last_reading.clear();
        overlay_undo_raw.clear();
        commit_matches = false;
        suppress_english = false;
    }

    vime_status enter_english_session() {
        vime_session *raw = nullptr;
        auto status = vime_session_create(dict.get(), VIME_ENGLISH, &raw);
        if (status != VIME_OK) return status;
        Session fresh(raw, vime_session_destroy);
        attach_session_filter(raw);
        if (!private_input) vime_session_set_store(raw, store.get());
        clear_host_state();
        session = std::move(fresh);
        layout = VIME_ENGLISH;
        applied_options = 0;
        return VIME_OK;
    }

    void commit_overlay_raw(Edits &edits) {
        auto *s = session.get();
        if (language == 0) {
            if (composing() || tail.active()) edits.insert(chinese_typed_commit(s));
        } else if (language == 1) {
            auto raw = japanese_all_raw_keys(s);
            if (!raw.empty()) edits.insert(raw);
            else if (composing()) edits.insert(typed_kana(vime_preedit(s)));
        }
        reset();
        english_overlay = false;
    }

    vime_status privacy(bool enabled) {
        if (private_input == enabled) return VIME_OK;
        calibration.clear();
        if (enabled) {
            sent_message.forget();
            left_context.clear();
            negative_evidence.clear();
            selection_fallback = {};
            suggestions_blocked_for_anchor = false;
        }
        reset();
        if (!enabled && !store) {
            vime_store *opened = nullptr;
            auto status = vime_store_open(store_path.empty() ? nullptr : store_path.c_str(), &opened);
            if (status != VIME_OK) return status;
            store.reset(opened);
        }
        private_input = enabled;
        vime_session_set_store(session.get(), enabled ? nullptr : store.get());
        // Reopen on the next non-private field to pick up external registrations.
        if (enabled && !store_path.empty()) store.reset();
        return VIME_OK;
    }

    vime_status acknowledge(std::string_view arg, uint64_t revision) {
        if (private_input) return VIME_UNSUPPORTED;
        if (!revision) {
            // JNI only carries a 32-bit command value. Keep both IDs lossless.
            auto colon = arg.find(':');
            if (colon == arg.npos || !positive_id(arg.substr(0, colon), revision)) return VIME_INVALID_ARGUMENT;
            arg.remove_prefix(colon + 1);
        }
        uint64_t event = 0;
        if (!positive_id(arg, event)) return VIME_INVALID_ARGUMENT;
        if (learning_suppressed || revision != receipt) return VIME_STALE;
        return vime_acknowledge(session.get(), revision, event);
    }

    vime_status select(uint32_t index, uint64_t revision, Edits &edits, bool word_boundary = false) {
        auto *s = session.get();
        if (!composing() && active() != 3 && !tail.active() && !next_suggestions.empty()) {
            if (revision && suggestion_revision && revision != suggestion_revision) return VIME_STALE;
            if (index >= next_suggestions.size()) return VIME_OUT_OF_RANGE;
            std::string chosen = next_suggestions[index];
            std::string replaces;
            if (auto it = suggestion_replaces.find(chosen); it != suggestion_replaces.end()) replaces = it->second;
            // A replacement applies only while the text still ends with what it replaces.
            const std::string_view ends(left_context.empty() ? inserted : left_context);
            if (!replaces.empty() && !ends.ends_with(replaces)) return VIME_STALE;
            receipt = 0;
            learning_suppressed = false;
            commit_matches = false;
            last_reading.clear();
            overlay_undo_raw.clear();
            if (active() == 1 && !private_input && !left_context.empty()) {
                // Teach the pick to the context it followed. An empty context
                // means the client withholds it (no learning in this field).
                std::string before = left_context;
                if (!inserted.empty() && !std::string_view(before).ends_with(inserted)) before += inserted;
                next_words.record(sentence_context(before), chosen, now_seconds());
            }
            if (!replaces.empty()) {
                std::u32string chars;
                decode(replaces, chars);
                edits.remove(chars.size());
                // The next lookup continues from the text before the replaced tail.
                if (std::string_view(left_context).ends_with(replaces))
                    left_context.resize(left_context.size() - replaces.size());
            }
            inserted = chosen;
            edits.insert(active() == 2 && word_boundary ? chosen + " " : chosen);
            refresh_suggestions(chosen);
            return VIME_OK;
        }
        if (tail.active()) {
            if (revision && revision != tail.revision) return VIME_STALE;
            auto choices = tail.choices(s, traditional);
            if (index >= choices.size()) return VIME_OUT_OF_RANGE;
            edits.insert(choices[index]);
            reset();
            return VIME_OK;
        }
        uint64_t display_rev = 0;
        auto items = build_display(std::max<uint32_t>(60u, index + 1), display_rev);
        if (index >= items.size()) return revision ? VIME_STALE : VIME_OUT_OF_RANGE;
        const auto &picked = items[index];
        if (picked.overlay) {
            if (revision && display_rev && revision != display_rev) return VIME_STALE;
            // Words chosen ahead of it stay (我 then a date for jintian).
            const std::string chosen_text = (active() == 0 ? chinese_chosen(s) : std::string{}) + picked.text;
            const uint32_t total_ja_keys = active() == 1 ? japanese_input_keys(s) : 0;
            if (active() == 1 && picked.consumed > 0 && picked.consumed < total_ja_keys) {
                const auto all_raw = japanese_all_raw_keys(s);
                std::u32string chars;
                if (decode(all_raw, chars) && picked.consumed < chars.size()) {
                    const auto rem = encode(std::u32string_view(chars).substr(picked.consumed));
                    reset();
                    vime_type(session.get(), rem.data(), rem.size());
                    edits.insert(chosen_text);
                    clear_post_commit_state();
                    return VIME_OK;
                }
            }
            const bool ja_undoable_overlay = active() == 1 && !private_input && !picked.is_emoji &&
                                             ((picked.flags & (VIME_PINYIN_KANJI | VIME_MIXED_ENGLISH)) ||
                                              (picked.flags == VIME_LITERAL && !picked.hint.empty()));
            std::string ov_reading = ja_undoable_overlay ? typed_kana(vime_preedit(s)) : std::string{};
            std::string ov_raw = ja_undoable_overlay ? japanese_all_raw_keys(s) : std::string{};
            const uint64_t ov_rev = display_rev ? display_rev : new_candidate_revision();
            edits.insert(chosen_text);
            reset();
            if (ja_undoable_overlay && !chosen_text.empty() && chosen_text != ov_reading) {
                last_reading = std::move(ov_reading);
                overlay_undo_raw = std::move(ov_raw);
                receipt = ov_rev;
                decoder_commit = chosen_text;
            }
            if ((active() == 0 || active() == 1) && ui_language() != 3 && !chosen_text.empty()) {
                inserted = chosen_text;
                refresh_suggestions(chosen_text);
            }
            return VIME_OK;
        }
        const std::string fb_key = (active() == 0 && !private_input && !picked.overlay) ? negative_feedback_key(s)
                                                                                           : std::string{};
        const uint32_t open_keys_count = uint32_t(chinese_open_keys(s));
        const bool skipped_lead = !fb_key.empty() && index > 0 && !items[0].overlay &&
                                  items[0].consumed == picked.consumed && picked.consumed == open_keys_count;
        const std::string skipped_text = skipped_lead ? items[0].text : std::string{};
        const std::string picked_text_key = picked.text;
        vime_candidate c{};
        auto status = vime_candidate_at(s, picked.native_index, &c);
        if (status != VIME_OK) return revision ? VIME_STALE : status;
        const std::string raw_text = c.text ? c.text : "";
        const std::string raw_reading = c.reading ? c.reading : "";
        const uint64_t cand_rev = c.revision;
        std::string previous = active() == 1 && !private_input ? typed_kana(vime_preedit(s)) : "";
        const char *text = nullptr;
        status = vime_select(s, revision ? revision : cand_rev, picked.native_index, &text);
        if (status != VIME_OK) return status;
        if (!fb_key.empty()) {
            if (skipped_lead) record_negative(fb_key, skipped_text, 1.0);
            clear_negative(fb_key, picked_text_key);
        }
        original_selection.clear();
        reconverted = false;
        commit_matches = false;
        last_reading = composing() ? "" : std::move(previous);
        overlay_undo_raw.clear();
        receipt = cand_rev;
        // A registered word or shortcut shows its expanded text; the words
        // chosen ahead of it stay in front (我 then 早安呀 for zaoan).
        std::string committed(text);
        if (active() == 1 && katakana_mode && (picked.flags & VIME_SPELLING) && !raw_reading.empty() &&
            raw_text == raw_reading) {
            committed = picked.text;
        }
        if (!committed.empty() && !held_templates.empty()) apply_held_templates(committed);
        if ((picked.flags & (VIME_REGISTERED | VIME_SHORTCUT)) && picked.text != raw_text) {
            if (committed.empty()) {
                held_templates.emplace_back(raw_text, picked.text);
            } else {
                const std::string_view word(raw_text);
                committed = (std::string_view(committed).ends_with(word)
                    ? committed.substr(0, committed.size() - word.size()) : std::string{}) + picked.text;
            }
        }
        if (active() == 1 && !composing() && committed == last_reading) last_reading.clear();
        if (!composing()) held_templates.clear();
        if (!composing() && !fb_key.empty()) {
            last_zh_commit_key = fb_key;
            last_zh_commit_text = committed;
        } else {
            last_zh_commit_key.clear();
            last_zh_commit_text.clear();
        }
        learning_suppressed = ((preferences & VIME_PREF_REGION_CN) && learning_excluded(committed)) ||
                              (active() == 2 && prediction_blocked(committed));
        // Undo checks what the editor actually received, while the decoder
        // retains its original template or word without host-added spacing.
        decoder_commit = text;
        inserted = active() == 2 && word_boundary ? committed + " " : committed;
        if (active() == 3) edits.direct(s);
        else edits.insert(inserted);
        highlighted.reset();
        if (!composing()) pinyin_letters_latched = false;
        if (active() == 1) live_surfaces.clear();
        const bool suggest = ui_language() != 3 &&
                             (active() != 2 || (word_boundary && !(picked.flags & VIME_MIXED_ENGLISH)));
        if (suggest && !composing() && !committed.empty()) refresh_suggestions(committed);
        else next_suggestions.clear();
        return VIME_OK;
    }

    // Space and Return preserve what was composed even if a learned
    // completion is ranked above the literal. Only a row tap accepts it.
    vime_status commit_korean(Edits &edits, bool space) {
        if (layout == VIME_CHEONJIIN) {
            while (composing() && ends_with_cheonjiin_dot(vime_preedit(session.get())))
                vime_backspace(session.get());
            if (!composing()) {
                reset();
                if (space) {
                    edits.insert(" ");
                    clear_post_commit_state();
                }
                return VIME_OK;
            }
        }
        uint64_t version = 0;
        auto items = build_display(60, version);
        for (uint32_t i = 0; i < items.size(); ++i)
            if (items[i].text == vime_preedit(session.get())) return select(i, version, edits, space);
        std::string literal = vime_preedit(session.get());
        reset();
        edits.insert(space ? literal + " " : literal);
        if (space) refresh_suggestions(literal);
        return VIME_OK;
    }

    // A conversion range shorter than the input (the user narrowed it).
    static bool ranged(const vime_session *s) {
        const auto range = kana_range(s);
        return !range.empty() && !range.ends_with("｜");
    }

    vime_status commit_japanese_unit(Edits &edits) {
        auto *s = session.get();
        if (!composing()) return VIME_OK;
        uint64_t version = 0;
        const auto items = build_display(60, version);
        const uint32_t total_keys = japanese_input_keys(s);
        if (highlighted) return select(*highlighted, 0, edits);
        if (reconverted && !items.empty()) return select(0, 0, edits);
        if (ranged(s) && !items.empty()) return select(0, 0, edits);
        if (shows_pinyin_letters(s, &items) || shows_mixed_english_letters(s)) {
            std::string committed = japanese_all_raw_keys(s);
            reset();
            if (!committed.empty()) {
                inserted = committed;
                edits.insert(committed);
                if (ui_language() != 3) refresh_suggestions(committed);
                else next_suggestions.clear();
            }
            return VIME_OK;
        }
        if (converts_live() && !ranged(s) && !items.empty() && is_live_candidate(items[0], total_keys))
            return select(0, 0, edits);
        std::string committed;
        if (converts_live() && !ranged(s)) committed = resolve_live_fallback(s, true);
        if (committed.empty()) committed = typed_kana(japanese_finalized_kana(s));
        reset();
        if (!committed.empty()) {
            inserted = committed;
            edits.insert(committed);
            if (ui_language() != 3) refresh_suggestions(committed);
            else next_suggestions.clear();
        }
        return VIME_OK;
    }

    void confirm(Edits &edits) {
        auto *s = session.get();
        if (tail.active()) {
            edits.insert(tail.literal(s));
            reset();
            return;
        }
        if (active() == 3) { reset(); return; }
        if (active() == 2 && composing()) { commit_korean(edits, false); return; }
        if (!composing()) return;
        if (active() == 1) {
            while (composing()) {
                if (commit_japanese_unit(edits) != VIME_OK) { reset(); break; }
                if (composing()) vime_set_range(s, 0);
            }
            return;
        }
        if (active() == 0) vime_set_caret(s, UINT32_MAX);
        if (composing()) vime_set_range(s, 0);
        bool raw_fallback = false;
        while (composing()) {
            // Prefix selections shorten the raw input or commit it.
            if (!vime_candidate_count(s) || select(highlighted.value_or(0), 0, edits) != VIME_OK) {
                edits.insert(std::string(vime_preedit(s)));
                raw_fallback = true;
                break;
            }
        }
        if (raw_fallback || composing()) {
            reset();
        } else {
            // select() already cleared composition and recorded receipt,
            // reconvert reading, and suggestions; keep them intact while
            // clearing only transient composition UI state.
            tail = {};
            leading.clear();
            highlighted.reset();
            grid_count = 0;
            expanded = false;
            tap_time.reset();
            punctuation = -1;
            pad.last = -1;
        }
    }

    vime_status change(int target, int code, bool english, Edits &edits) {
        if (target < 0 || target > 2 || code < 0 || code >= int(std::size(layouts)))
            return VIME_INVALID_ARGUMENT;
        suppress_english = false;
        if (english_overlay && english && target == language) return VIME_OK;
        const bool was_overlay = std::exchange(english_overlay, false);
        uint32_t next = target == 0 ? layouts[code] : target == 1 ? uint32_t(VIME_ROMAJI) :
                        code == 1 ? uint32_t(VIME_CHEONJIIN) : uint32_t(VIME_KOREAN);
        if (english) next = VIME_ENGLISH;
        if (session && next == layout) {
            if (was_overlay) { confirm(edits); clear_host_state(); }
            return receipt ? VIME_OK : apply_scheme();
        }
        vime_session *raw = nullptr;
        auto status = vime_session_create(dict.get(), next, &raw);
        if (status != VIME_OK) return status;
        Session fresh(raw, vime_session_destroy);
        if (next == VIME_SHUANGPIN && !labels.scheme.empty()) {
            status = vime_set_shuangpin(raw, labels.scheme.c_str());
            if (status != VIME_OK) return status;
        }
        if (!private_input) vime_session_set_store(raw, store.get());
        attach_session_filter(raw);
        auto flags = options(next);
        if (flags && (status = vime_set_options(raw, flags)) != VIME_OK) return status;
        if (target == 0 && !english) {
            if ((status = vime_set_script(raw, script(code))) != VIME_OK) return status;
            traditional = preferences & script_bit(code);
            chinese = code;
        }
        if (target == 2 && !english) korean = code;
        if (target != 1 && !english) katakana_mode = false;
        sync_date(raw, next);
        if (session) { confirm(edits); clear_host_state(); }
        session = std::move(fresh);
        language = target;
        layout = next;
        if (layout == VIME_SHUANGPIN) applied_scheme = labels.scheme;
        applied_options = flags;
        return VIME_OK;
    }

    bool is_wubi_reverse_lookup(std::string &query) const {
        query.clear();
        auto *s = session.get();
        if (layout != VIME_WUBI || !composing() || tail.active() || !caret_at_end(s)) return false;
        std::string chosen = chinese_chosen(s);
        if (!chosen.empty()) return false;
        const char *keys = vime_chinese_keys(s);
        std::string_view raw(keys ? keys : vime_preedit(s));
        if (raw.empty() || raw[0] != 'z') return false;
        for (char c : raw) if (c < 'a' || c > 'z') return false;
        query.assign(raw.substr(1));
        return true;
    }

    static bool is_exact_shape_code(uint32_t target_layout, std::string_view open_keys) {
        if (target_layout == VIME_CANGJIE) {
            if (open_keys.size() != 5) return false;
            for (char c : open_keys) if (c < 'a' || c > 'z') return false;
            return true;
        }
        if (target_layout == VIME_WUBI) {
            if (open_keys.size() != 4) return false;
            for (char c : open_keys) if (c < 'a' || c > 'y') return false;
            return true;
        }
        return false;
    }

    std::pair<std::vector<std::string>, uint32_t> exact_shape_surfaces(uint32_t &first_display_index) const {
        first_display_index = 0;
        std::vector<std::string> surfaces;
        auto *s = session.get();
        if (active() != 0 || !composing() || tail.active() || !caret_at_end(s) || !chinese_chosen(s).empty())
            return {surfaces, 0};
        const char *raw_keys = vime_chinese_keys(s);
        const std::string_view open_keys(raw_keys ? raw_keys : "");
        if (!is_exact_shape_code(layout, open_keys)) return {surfaces, 0};
        const uint32_t len = uint32_t(open_keys.size());
        uint64_t rev = 0;
        const auto items = build_display(60u, rev);
        bool have_first = false;
        for (uint32_t i = 0; i < items.size(); ++i) {
            const auto &item = items[i];
            if (item.overlay || item.consumed != len) continue;
            if (item.reading.find(' ') != std::string::npos) continue;
            if (item.flags & (VIME_COMPLETION | VIME_SPELLING | VIME_MIXED_ENGLISH | VIME_INITIALS)) continue;
            if (!have_first) {
                first_display_index = i;
                have_first = true;
            }
            if (std::find(surfaces.begin(), surfaces.end(), item.text) == surfaces.end())
                surfaces.push_back(item.text);
        }
        return {surfaces, len};
    }

    vime_status type(std::string_view text, Edits &edits) {
        auto *s = session.get();
        if (active() == 3 && suppress_english) {
            if (is_english_word_text(text)) {
                edits.insert(text);
                return VIME_OK;
            }
            suppress_english = false;
        }
        if (active() == 0 && layout != VIME_NINE_KEY && !text.empty()) {
            if (text.size() > 1 && text.find_first_not_of("0123456789.") == text.npos && tail.active() && tail.amount) {
                for (size_t i = 0; i < text.size(); ++i) {
                    auto st = type(text.substr(i, 1), edits);
                    if (st != VIME_OK) return st;
                }
                return VIME_OK;
            }
            if (text.size() > 1 && !composing() && !tail.active()) {
                size_t split = 0;
                while (split < text.size() && ((text[split] >= 'a' && text[split] <= 'z') || text[split] == '\''))
                    ++split;
                const auto suffix = text.substr(split);
                const bool tone_only = layout == VIME_JYUTPING && suffix.size() == 1 && tone_key(suffix[0]);
                if (split > 0 && text[0] != '\'' && !suffix.empty() && !tone_only &&
                    suffix[0] >= '0' && suffix[0] <= '9' &&
                    suffix.find_first_not_of("0123456789.") == suffix.npos) {
                    auto status = prepare();
                    if (status != VIME_OK) return status;
                    status = vime_type(s, text.data(), split);
                    if (status != VIME_OK) return status;
                    for (size_t i = 0; i < suffix.size(); ++i) {
                        status = type(suffix.substr(i, 1), edits);
                        if (status != VIME_OK) return status;
                    }
                    return VIME_OK;
                }
            }
            bool tone = layout == VIME_JYUTPING && composing() && text.size() == 1 && tone_key(text[0]);
            if (tail.active() || (!tone && text.find_first_not_of("0123456789") == text.npos)) {
                if (text.size() > max_input || tail.keys.size() + text.size() > max_input)
                    return VIME_INVALID_INPUT;
                if (tail.append(s, layout, text)) {
                    grid_count = 0;
                    receipt = 0;
                    return VIME_OK;
                }
                bool retype = tail.active() && tail.amount;
                confirm(edits);
                if (retype && text.find_first_not_of("abcdefghijklmnopqrstuvwxyz") == text.npos)
                    return type(text, edits);
                edits.insert(text);
                return VIME_OK;
            }
        }
        if (active() == 0 && layout == VIME_SHUANGPIN && !tail.active() && text == ";" &&
            (!composing() || (labels.scheme != "mspy" && labels.scheme != "sogou"))) {
            confirm(edits);
            edits.insert(text);
            clear_post_commit_state();
            return VIME_OK;
        }
        if (active() == 0 && (layout == VIME_CANGJIE || layout == VIME_WUBI) && !tail.active() &&
            !text.empty() && text.find_first_not_of("abcdefghijklmnopqrstuvwxyz") == text.npos) {
            auto status = prepare();
            if (status != VIME_OK) return status;
            for (char ch : text) {
                uint32_t first_idx = 0;
                if (exact_shape_surfaces(first_idx).first.size() >= 1) {
                    status = select(first_idx, 0, edits);
                    if (status != VIME_OK) return status;
                    s = session.get();
                    status = prepare();
                    if (status != VIME_OK) return status;
                }
                status = vime_type(s, &ch, 1);
                if (status != VIME_OK) return status;
                if (exact_shape_surfaces(first_idx).first.size() == 1) {
                    status = select(first_idx, 0, edits);
                    if (status != VIME_OK) return status;
                    s = session.get();
                }
            }
            return VIME_OK;
        }
        auto status = prepare();
        if (status != VIME_OK) return status;
        status = vime_type(s, text.data(), text.size());
        if (status == VIME_OK && active() == 3) edits.direct(s);
        return status;
    }

    /// Types `shown` again in place of the composition. A romanized kana may
    /// cover several input keys, so the reading is rebuilt atomically
    /// instead of erasing one byte.
    vime_status retype(const std::u32string &shown) {
        auto new_text = encode(shown);
        vime_session *tmp = nullptr;
        auto status = vime_session_create(dict.get(), layout, &tmp);
        if (status != VIME_OK) return status;
        Session fresh(tmp, vime_session_destroy);
        attach_session_filter(tmp);
        if (!private_input) vime_session_set_store(tmp, store.get());
        if ((status = vime_set_options(tmp, applied_options)) != VIME_OK) return status;
        sync_date(tmp, layout);
        if (pinyin_letters_latched && layout == VIME_ROMAJI) {
            for (char32_t ch : shown) {
                auto step = encode(std::u32string_view(&ch, 1));
                status = vime_type(tmp, step.data(), step.size());
                if (status != VIME_OK) return status;
            }
        } else {
            status = vime_type(tmp, new_text.c_str(), new_text.size());
            if (status != VIME_OK) return status;
        }
        session.swap(fresh);
        return VIME_OK;
    }

    /// The client's kana pad edits the last kana itself (a repeated tap,
    /// dakuten or small kana) and sends the result.
    vime_status replace_last_kana(std::string_view text) {
        std::u32string next, shown;
        if (active() != 1 || !decode(text, next) || next.size() != 1 || !is_key(VIME_JA, next[0]))
            return VIME_INVALID_ARGUMENT;
        decode(vime_preedit(session.get()), shown);
        if (shown.empty()) return VIME_OUT_OF_RANGE;
        if (is_key(VIME_JA, shown.back()) && vime_backspace(session.get()) == VIME_OK) {
            auto rep = encode(next);
            if (vime_type(session.get(), rep.data(), rep.size()) == VIME_OK) return VIME_OK;
        }
        shown.back() = next[0];
        return retype(shown);
    }

    vime_status kana(std::string_view command, int key, int flick, Edits &edits) {
        if (active() != 1 || key < 0 || key >= 10 || flick < 0 || flick > 4) return VIME_INVALID_ARGUMENT;
        auto *s = session.get();
        if (highlighted && !english_overlay && composing() && !tail.active()) {
            if (command != "kana") return VIME_OK;
            pad.last = -1;
            auto status = select(*highlighted, 0, edits);
            if (status != VIME_OK) return status;
            highlighted.reset();
        }
        auto now = KanaPad::Clock::now();
        std::u32string shown;
        decode(vime_preedit(s), shown);
        char32_t replace = 0;
        // A toggle still open: the same key keeps cycling, also after ↶.
        const int open = pad.last >= 0 && now - pad.time < std::chrono::seconds(1) ? pad.last : -1;
        if (!shown.empty()) {
            if (command != "kana") replace = KanaPad::modify(shown.back(), command == "kanaUndo");
            else if (!flick && open == key)
                replace = KanaPad::step(KanaPad::cycles[key], shown.back(), 1);
        }
        pad.last = -1;
        if (command != "kana" && !replace) return VIME_OK;
        char32_t next = replace ? replace : KanaPad::rows[key][flick];
        auto text = encode({&next, 1});
        if (!is_key(VIME_JA, next) && !japanese_symbol(next)) {
            confirm(edits);
            edits.insert(text);
            clear_post_commit_state();
            return VIME_OK;
        }
        if (replace) {
            bool replaced = false;
            if (is_key(VIME_JA, shown.back()) && vime_backspace(s) == VIME_OK)
                replaced = vime_type(s, text.data(), text.size()) == VIME_OK;
            if (!replaced) {
                shown.back() = next;
                auto status = retype(shown);
                if (status != VIME_OK) return status;
            }
        } else {
            auto status = type(text, edits);
            if (status != VIME_OK) return status;
        }
        if (command == "kana" && flick == 0) { pad.last = key; pad.time = now; }
        if (command == "kanaUndo" && open >= 0) { pad.last = open; pad.time = now; }
        return VIME_OK;
    }

    // Use the same eligibility rules for the displayed menu and the eventual action.
    void menu_characters(const DisplayItem &picked_item, std::u32string &chars, size_t open_len) {
        const auto &overlay = picked_item.overlay;
        const auto consumed = picked_item.consumed;
        const auto flags = picked_item.flags;
        chars.clear();
        if (active() != 0 || (flags & VIME_CALENDAR)) return;
        if (overlay) {
            std::string wubi_py;
            if (consumed != 0 && consumed != open_len && !is_wubi_reverse_lookup(wubi_py)) return;
        } else if (consumed != open_len) {
            return;
        }
        if (!decode(picked_item.text, chars) || chars.size() < 2 || chars.size() > 8 ||
            !std::all_of(chars.begin(), chars.end(), ideograph))
            chars.clear();
    }

    vime_status menu(std::string_view cmd, uint32_t index, std::string_view arg, uint64_t revision, Edits &edits) {
        const bool commit = cmd == "chooseCharacter";
        const bool grid = commit ? arg.starts_with("expanded:") : arg == "expanded";
        vime_candidate c{};
        auto *s = session.get();
        uint64_t display_rev = 0;
        auto items = build_display(std::max<uint32_t>(60u, index + 1), display_rev);
        if (index >= items.size() || (grid && (index >= grid_count || grid_revision != display_rev)) ||
            (revision && display_rev != revision)) return VIME_STALE;
        const DisplayItem picked_item = items[index];
        if (picked_item.overlay) {
            if (cmd == "forgetCandidate") return VIME_UNSUPPORTED;
            std::u32string chars;
            menu_characters(picked_item, chars, chinese_open_keys(s));
            if (!commit) {
                std::string list;
                for (auto ch : chars) add(list, quote(encode(std::u32string_view(&ch, 1))));
                edits.fields = ",\"characters\":[" + list + "]";
                return VIME_OK;
            }
            if (chars.empty()) return VIME_UNSUPPORTED;
            if (grid) arg.remove_prefix(9);
            if (arg.empty()) return VIME_INVALID_ARGUMENT;
            uint32_t offset = 0;
            auto parsed = std::from_chars(arg.data(), arg.data() + arg.size(), offset);
            if (parsed.ec != std::errc{} || parsed.ptr != arg.data() + arg.size()) return VIME_INVALID_ARGUMENT;
            if (offset >= chars.size()) return VIME_OUT_OF_RANGE;
            std::string chosen_prefix = chinese_chosen(s);
            if (!held_templates.empty()) apply_held_templates(chosen_prefix);
            edits.insert(chosen_prefix + encode(std::u32string_view(chars).substr(offset, 1)));
            reset();
            return VIME_OK;
        }
        index = picked_item.native_index;
        if (vime_candidate_at(s, index, &c) != VIME_OK ||
            (revision && c.revision != revision)) return VIME_STALE;
        if (cmd == "forgetCandidate") {
            auto status = forget_word(s, c.revision, index);
            if (status == VIME_OK) {
                highlighted.reset();
                live_surfaces.clear();
                next_suggestions.clear();
                suggestion_revision = 0;
                suggestions_blocked_for_anchor = false;
                chinese_tail.clear();
                std::erase_if(negative_evidence, [&](const auto &kv) {
                    const auto tab = kv.first.find('\t');
                    return tab != std::string::npos &&
                           std::string_view(kv.first).substr(tab + 1) == picked_item.text;
                });
            }
            return status;
        }
        std::u32string chars;
        menu_characters(picked_item, chars, chinese_open_keys(s));
        if (!commit) {
            std::string list;
            for (auto ch : chars) add(list, quote(encode(std::u32string_view(&ch, 1))));
            edits.fields = ",\"characters\":[" + list + "]";
            if (vime_candidate_flags(s, c.revision, index) & VIME_LEARNED)
                edits.fields += ",\"forget\":" + quote(c.text);
            return VIME_OK;
        }
        if (grid) arg.remove_prefix(9);
        if (arg.empty()) return VIME_INVALID_ARGUMENT;
        uint32_t offset = 0;
        auto parsed = std::from_chars(arg.data(), arg.data() + arg.size(), offset);
        if (parsed.ec != std::errc{} || parsed.ptr != arg.data() + arg.size()) return VIME_INVALID_ARGUMENT;
        if (offset >= chars.size()) return VIME_OUT_OF_RANGE;
        std::string chosen_prefix = chinese_chosen(s);
        if (!held_templates.empty()) apply_held_templates(chosen_prefix);
        edits.insert(chosen_prefix + encode(std::u32string_view(chars).substr(offset, 1)));
        reset();
        return VIME_OK;
    }

    bool hidden(std::string_view text) const {
        return (preferences & VIME_PREF_REGION_CN) && text.find("🇹🇼") != text.npos;
    }

    vime_status search(const char *text, Edits &edits) const {
        KanaInput input;
        if (!decode(text, input.keys)) return VIME_INVALID_INPUT;
        if (input.keys.size() > 64) input.keys.resize(64);
        for (auto &key : input.keys) if (key >= 'A' && key <= 'Z') key += 'a' - 'A';
        auto query = encode(input.keys);
        std::string matches;
        if (!query.empty()) {
            struct Matches {
                const vime_host *host;
                std::vector<std::string> seen;
                std::string &items;
            } context{this, {}, matches};
            auto status = vime_emoji_search(dict.get(), query.c_str(), 64,
                [](void *out, const char *emoji, const char *, uint32_t) {
                    auto &m = *static_cast<Matches *>(out);
                    if (m.seen.size() >= 40) return;
                    std::string sym(emoji);
                    if (auto it = m.host->emoji_tones.find(sym); it != m.host->emoji_tones.end())
                        sym = it->second;
                    if (m.host->hidden(sym) ||
                        std::find(m.seen.begin(), m.seen.end(), sym) != m.seen.end())
                        return;
                    m.seen.push_back(sym);
                    add(m.items, quote(sym));
                }, &context);
            if (status != VIME_OK && status != VIME_INVALID_INPUT) return status;
        }
        edits.fields = ",\"reading\":" + quote(transcribe(input, true) ? input.display : query)
                     + ",\"results\":[" + matches + "]";
        return VIME_OK;
    }

    vime_status act(std::string_view cmd, int value, int extra, const char *text, uint64_t revision, Edits &edits) {
        auto *s = session.get();
        // JNI has one 32-bit value (the row index). Pass a displayed
        // revision separately as decimal text, preserving legacy empty calls.
        if ((cmd == "select" || cmd == "selectExpanded" || cmd == "rankFreeze" ||
             cmd == "rejectLearning") && !revision && *text && !positive_id(text, revision))
            return VIME_INVALID_ARGUMENT;
        if (cmd == "rejectLearning") {
            if (private_input) return VIME_UNSUPPORTED;
            if (!revision || revision != receipt || learning_suppressed || !pending_learning(s))
                return VIME_STALE;
            learning_suppressed = true;
            next_suggestions.clear();
            last_reading.clear();
            commit_matches = false;
            return VIME_OK;
        }
        if (revision && (cmd == "select" || cmd == "selectExpanded" || cmd == "rankFreeze")) {
            const auto shown = tail.active() ? tail.revision :
                !composing() && !next_suggestions.empty() ? suggestion_revision : candidate_revision(s);
            if (revision != shown) return VIME_STALE;
        }
        if (tail.active()) {
            if (cmd == "rankFinish" || cmd == "restore" || cmd == "chooseCharacter" ||
                cmd == "forgetCandidate") return VIME_STALE;
            if (cmd == "rankFreeze") return revision && revision != tail.revision ? VIME_STALE : VIME_OK;
            if (cmd == "setRange" || cmd == "setCaret" || cmd == "moveCaret" ||
                cmd == "lockNext" || cmd == "chooseSyllable" || cmd == "candidateActions")
                return VIME_UNSUPPORTED;
        }
        if (cmd == "rankBegin") {
            if (value <= 0) return VIME_INVALID_ARGUMENT;
            RankInput job;
            auto status = rank_input(this, revision, uint32_t(value), job);
            if (status != VIME_OK) return status;
            // Presentation may insert loanwords, emoji and translations or hide a
            // prediction. The scorer must use the same indices as rank_finish.
            std::string candidates;
            for (const auto &word : job.candidates) add(candidates, quote(word));
            edits.fields = ",\"rankCount\":" + std::to_string(job.candidates.size())
                + ",\"rankCandidates\":[" + candidates + "],\"rankReading\":" + quote(job.reading);
            if (job.mixed_corrections)
                edits.fields += ",\"rankMixedCorrections\":" + std::to_string(job.mixed_corrections);
            return VIME_OK;
        }
        if (cmd == "rankFinish") {
            std::string_view list(text);
            // JNI's numeric argument is 32 bits. Carry the original
            // revision as a decimal prefix in that binding.
            if (!revision) {
                auto colon = list.find(':');
                if (colon == list.npos || !positive_id(list.substr(0, colon), revision))
                    return VIME_INVALID_ARGUMENT;
                list.remove_prefix(colon + 1);
            }
            int32_t costs[8]{};
            uint32_t count = 0;
            for (;;) {
                if (list.empty() || count == std::size(costs)) return VIME_INVALID_ARGUMENT;
                auto end = list.data() + list.size();
                auto parsed = std::from_chars(list.data(), end, costs[count++]);
                if (parsed.ec != std::errc{}) return VIME_INVALID_ARGUMENT;
                if (parsed.ptr == end) break;
                if (*parsed.ptr != ',') return VIME_INVALID_ARGUMENT;
                list.remove_prefix(size_t(parsed.ptr - list.data()) + 1);
            }
            return finish_rank(revision, costs, count);
        }
        if (cmd == "chineseCharacterReadings") {
            edits.fields = ",\"reading\":" + quote(chinese_character_readings(dict.get()));
            return VIME_OK;
        }
        if (cmd == "lookupSpellings") {
            if (!dict) return VIME_BAD_DICTIONARY;
            const uint32_t limit = uint32_t(std::clamp<int>(value > 0 ? value : 8, 1, 16));
            const uint32_t target_layout = extra == 1 ? uint32_t(VIME_NINE_KEY) : uint32_t(VIME_ZH);
            const uint32_t out_script = script(chinese);
            std::string entries;
            size_t count = 0;
            for (std::string_view rest = text; !rest.empty() && count < 128;) {
                auto end = rest.find('\n');
                auto sp = rest.substr(0, end);
                rest = end == rest.npos ? std::string_view{} : rest.substr(end + 1);
                if (sp.ends_with('\r')) sp.remove_suffix(1);
                if (sp.empty()) continue;
                ++count;
                vime_session *raw_tmp = nullptr;
                if (vime_session_create(dict.get(), target_layout, &raw_tmp) != VIME_OK) continue;
                Session tmp(raw_tmp, vime_session_destroy);
                attach_session_filter(tmp.get());
                vime_set_options(tmp.get(), options(target_layout) & ~(VIME_MIXED_ENGLISH | VIME_HOLD_PREFIX | VIME_SPELLING));
                if (!private_input && store) vime_session_set_store(tmp.get(), store.get());
                std::string cands_json;
                if (vime_type(tmp.get(), sp.data(), sp.size()) == VIME_OK) {
                    const uint32_t open_len = uint32_t(chinese_open_keys(tmp.get()));
                    const uint32_t total = vime_candidate_count(tmp.get());
                    uint32_t emitted = 0;
                    for (uint32_t i = 0; i < total && emitted < limit; ++i) {
                        vime_candidate c{};
                        if (vime_candidate_at(tmp.get(), i, &c) != VIME_OK) break;
                        const auto flags = vime_candidate_flags(tmp.get(), c.revision, i);
                        std::string genuine;
                        bool is_sentence = false;
                        if (!chinese_candidate_detail(tmp.get(), i, genuine, is_sentence)) genuine = c.text ? c.text : "";
                        std::string surf = out_script != VIME_ORIGINAL
                            ? convert_script(dict.get(), genuine, out_script) : genuine;
                        if (surf.empty()) surf = genuine;
                        if ((flags & (VIME_COMPLETION | VIME_SPELLING)) &&
                            (prediction_blocked(genuine) || learning_excluded(genuine) ||
                             prediction_blocked(surf) || learning_excluded(surf)))
                            continue;
                        const bool covers = open_len > 0 && c.consumed == open_len;
                        const bool user_phrase = (flags & (VIME_LEARNED | VIME_REGISTERED | VIME_SHORTCUT)) != 0;
                        add(cands_json, "{\"text\":" + quote(surf) + ",\"genuine\":" + quote(genuine)
                            + ",\"reading\":" + quote(c.reading ? c.reading : "")
                            + ",\"coversInput\":" + (covers ? "true" : "false")
                            + ",\"userPhrase\":" + (user_phrase ? "true" : "false")
                            + ",\"sentence\":" + (is_sentence ? "true" : "false") + "}");
                        ++emitted;
                    }
                }
                add(entries, "{\"spelling\":" + quote(sp) + ",\"candidates\":[" + cands_json + "]}");
            }
            edits.fields = ",\"spellings\":[" + entries + "]";
            return VIME_OK;
        }
        if (cmd == "setSentenceCorrection") {
            if (private_input || active() != 0 || !composing() || tail.active() || !caret_at_end(s))
                return VIME_UNSUPPORTED;
            if (!revision || revision != candidate_revision(s)) return VIME_STALE;
            std::string_view body(text);
            if (body.empty()) {
                sentence_overlay.reset();
                refresh_candidates(s);
                return VIME_OK;
            }
            auto tab = body.find('\t');
            auto genuine = body.substr(0, tab);
            auto reading = tab == body.npos ? std::string_view{} : body.substr(tab + 1);
            if (genuine.empty()) return VIME_INVALID_INPUT;
            const uint32_t out_script = script(chinese);
            std::string surf = out_script != VIME_ORIGINAL ? convert_script(dict.get(), genuine, out_script)
                                                           : std::string(genuine);
            if (surf.empty()) surf.assign(genuine);
            if (prediction_blocked(genuine) || learning_excluded(genuine) ||
                prediction_blocked(surf) || learning_excluded(surf))
                return VIME_OK;
            const uint64_t next_rev = refresh_keeping_overlays(s);
            sentence_overlay = SentenceCorrectionOverlay{next_rev, std::move(surf), std::string(genuine),
                                                         std::string(reading), value != 0};
            return VIME_OK;
        }
        if (cmd == "setGenerated") {
            // Sentences generated under the typed keys (simplified, one a
            // line, best first); value 1 lets the first lead.
            if (private_input || active() != 0 || !composing() || tail.active() || !caret_at_end(s))
                return VIME_UNSUPPORTED;
            if (!revision || revision != candidate_revision(s)) return VIME_STALE;
            std::vector<std::string> lines;
            for (std::string_view rest = text; !rest.empty() && lines.size() < 3;) {
                auto end = rest.find('\n');
                std::string line(rest.substr(0, end));
                rest = end == rest.npos ? std::string_view{} : rest.substr(end + 1);
                if (line.empty() || prediction_blocked(line) || learning_excluded(line)) continue;
                lines.push_back(std::move(line));
            }
            const uint64_t next_rev = refresh_keeping_overlays(s);
            generated_overlays.clear();
            for (size_t i = 0; i < lines.size(); ++i)
                generated_overlays.push_back({next_rev, lines[i], lines[i], "", i == 0 && value != 0});
            return VIME_OK;
        }
        if (cmd == "rankFreeze" || cmd == "expandedCandidates" || cmd == "candidateActions" ||
            cmd == "deleteStepsBegin" || cmd == "hostChanged" || (cmd == "setExpanded" && value)) {
            katakana_rank.clear_pending();
            vime_rank_freeze(s);
        }
        if (cmd == "state" || cmd == "expandedCandidates" || cmd == "rankFreeze") return VIME_OK;
        if (cmd == "deleteStepsBegin" || cmd == "deleteStep") {
            tap_time.reset();
            pad.last = -1;
            highlighted.reset();
            receipt = 0;
            commit_matches = false;
            last_reading.clear();
            original_selection.clear();
            reconverted = false;
            calibration.clear();
            if (cmd == "deleteStepsBegin") {
                chinese_tail.clear();
                next_suggestions.clear();
                deletion.begin(s, composing());
                if (active() == 3) reset();
            }
            auto taken = deletion.step(s, tail, cmd == "deleteStep" ? value : 0, edits);
            edits.fields = ",\"deleteTaken\":" + quote(taken);
            if (!composing()) pinyin_letters_latched = false;
            if (english_overlay && !composing() && !tail.active()) return enter_english_session();
            return VIME_OK;
        }
        if (cmd != "hostChanged" && cmd != "setLeftContext" && cmd != "keyInfo" &&
            cmd != "calibrationBackspace" && cmd != "dismissSuggestions") deletion = {};
        if (cmd == "flushCalibration") {
            if (private_input) return VIME_OK;
            return calibration.flush(calibration_path()) ? VIME_OK : VIME_IO_ERROR;
        }
        if (cmd == "calibrationBackspace") {
            if (value) calibration.clear();
            else calibration.backspace();
            return VIME_OK;
        }
        if (cmd == "calculation") {
            auto fields = calculation::fields(text);
            if (!fields.empty()) edits.fields = "," + fields;
            return VIME_OK;
        }
        if (cmd == "catalogs") {
            edits.fields = ",\"catalogs\":" + catalogs(this);
            return VIME_OK;
        }
        if (cmd == "keyInfo") {
            edits.fields = "," + labels.fields(ui_language(), english_overlay ? uint32_t(VIME_ENGLISH) : layout,
                                               preferences, dict.get(), {}, value != 0);
            return VIME_OK;
        }
        if (cmd == "shuangpinScheme") return set_scheme(text);
        if (cmd == "configure") {
            if (*text) {
                auto status = set_scheme(text);
                if (status != VIME_OK) return status;
            }
            return configure(value);
        }
        if (cmd == "systemLexicon") return set_system_lexicon(text);
        if (cmd == "clearLearning") {
            std::string_view arg(text);
            std::string forget_lang, forget_surface;
            auto run_clear = [&](Personal &target) -> vime_status {
                if (arg.starts_with("forget\t")) {
                    std::string_view rest = arg.substr(7);
                    auto lang = take_field(rest, '\t');
                    auto raw_reading = take_field(rest, '\t');
                    auto surface = rest;
                    if (lang.empty() || (lang != "ko" && raw_reading.empty()) || surface.empty())
                        return VIME_INVALID_INPUT;
                    forget_lang.assign(lang);
                    forget_surface.assign(surface);
                    std::string reading(raw_reading);
                    if (lang == "ja") {
                        std::u32string chars;
                        if (!decode(raw_reading, chars)) return VIME_INVALID_INPUT;
                        for (auto &c : chars) if (c >= U'ァ' && c <= U'ヶ') c -= 0x60;
                        reading = encode(chars);
                    }
                    try {
                        LearnedRequest{"forget", std::string(lang), std::string(surface), std::move(reading), ""}
                            .run(target, dict.get());
                    } catch (decltype(VIME_OK) err) {
                        if (err != VIME_STALE) return vime_status(err);
                    } catch (vime_status err) {
                        if (err != VIME_STALE) return err;
                    }
                    return VIME_OK;
                }
                if (arg != "all" && arg != "zh" && arg != "ja" && arg != "ko") return VIME_INVALID_ARGUMENT;
                try {
                    LearnedRequest{"clear", std::string(arg), "", "", ""}.run(target, dict.get());
                } catch (decltype(VIME_OK) err) { return vime_status(err); }
                catch (vime_status err) { return err; }
                return VIME_OK;
            };
            if (!store_path.empty()) {
                Personal disk(store_path);
                if (disk.open() != VIME_OK) return VIME_CORRUPT_STORE;
                if (auto res = run_clear(disk); res != VIME_OK) return res;
                if (store && !private_input) {
                    *store->data = std::move(disk);
                    vime_session_set_store(s, store.get());
                }
            } else if (store && !private_input) {
                if (auto res = run_clear(*store->data); res != VIME_OK) return res;
                vime_session_set_store(s, store.get());
            }
            if (arg == "all" || arg == "ja") next_words.clear();
            if (arg == "all" || arg == "zh") negative_evidence.clear();
            else if (forget_lang == "zh" && !forget_surface.empty()) {
                std::erase_if(negative_evidence, [&](const auto &kv) {
                    const auto tab = kv.first.find('\t');
                    return tab != std::string::npos &&
                           std::string_view(kv.first).substr(tab + 1) == forget_surface;
                });
            }
            if (arg == "all") {
                calibration = {};
                calibration_loaded = false;
                if (!store_path.empty() && unlink(calibration_path().c_str()) && errno != ENOENT)
                    return VIME_IO_ERROR;
            }
            clear_post_commit_state();
            live_surfaces.clear();
            sent_message.forget();
            return VIME_OK;
        }
        if (cmd == "syncUserDictionary") {
            if (value != 0 && value != 1) return VIME_INVALID_ARGUMENT;
            const bool ja = value == 1;
            Registry reg{dict.get(), ja};
            try {
                for (std::string_view rest = text; !rest.empty();) {
                    auto line = take_field(rest, '\n');
                    if (line.empty()) continue;
                    auto reading = take_field(line, '\t');
                    auto surface = take_field(line, '\t');
                    if (ja) {
                        auto kind = take_field(line, '\t');
                        reg.append(reading, surface, kind == "shortcut", std::string(line));
                    } else {
                        reg.append(reading, surface, false, std::string(line));
                    }
                }
                auto apply_reg = [&](Personal &target) -> vime_status {
                    return target.edit([&](PersonalWords &words) -> vime_status {
                        reg.apply(words, false);
                        return VIME_OK;
                    });
                };
                if (!store_path.empty()) {
                    Personal disk(store_path);
                    if (disk.open() != VIME_OK) return VIME_CORRUPT_STORE;
                    if (auto res = apply_reg(disk); res != VIME_OK) return res;
                    if (store && !private_input) {
                        *store->data = std::move(disk);
                        vime_session_set_store(s, store.get());
                    }
                } else if (store && !private_input) {
                    if (auto res = apply_reg(*store->data); res != VIME_OK) return res;
                    vime_session_set_store(s, store.get());
                }
                return VIME_OK;
            } catch (decltype(VIME_OK) err) { return vime_status(err); }
            catch (vime_status err) { return err; }
        }
        if (cmd == "importEvents") {
            std::string_view rest(text);
            auto header = take_field(rest, '\n');
            if (header.ends_with('\r')) header.remove_suffix(1);
            if (header != "VIME-EVENTS\t1") return VIME_INVALID_INPUT;
            struct Row { std::string keys, reading, text; };
            std::vector<Row> rows;
            std::vector<vime_user_event> events;
            uint32_t total = 0;
            const bool check_exclusions = (value != 0) || ((preferences & VIME_PREF_REGION_CN) != 0);
            auto valid_field = [](std::string_view v) {
                if (v.empty() || v.size() > 1024) return false;
                for (unsigned char c : v) if (c < 32 || c == 127) return false;
                std::u32string tmp;
                return decode(v, tmp);
            };
            while (!rest.empty()) {
                auto line = take_field(rest, '\n');
                if (line.ends_with('\r')) line.remove_suffix(1);
                if (line.empty()) continue;
                if (line.size() > 4096 || total >= 100000) return VIME_INVALID_INPUT;
                std::string_view fields[7];
                size_t start = 0;
                for (int i = 0; i < 7; ++i) {
                    const auto end = line.find('\t', start);
                    if ((end == line.npos) != (i == 6)) return VIME_INVALID_INPUT;
                    fields[i] = line.substr(start, end == line.npos ? line.size() - start : end - start);
                    start = end == line.npos ? line.size() : end + 1;
                }
                vime_user_event ev{};
                auto parse_u64 = [](std::string_view s, uint64_t &out) {
                    auto r = std::from_chars(s.data(), s.data() + s.size(), out);
                    return r.ec == std::errc{} && r.ptr == s.data() + s.size();
                };
                auto parse_u32 = [](std::string_view s, uint32_t &out) {
                    auto r = std::from_chars(s.data(), s.data() + s.size(), out);
                    return r.ec == std::errc{} && r.ptr == s.data() + s.size();
                };
                auto parse_i32 = [](std::string_view s, int32_t &out) {
                    auto r = std::from_chars(s.data(), s.data() + s.size(), out);
                    return r.ec == std::errc{} && r.ptr == s.data() + s.size();
                };
                if (!parse_u64(fields[0], ev.event_id) || !ev.event_id ||
                    !parse_u32(fields[1], ev.language) || !parse_u32(fields[2], ev.kind) ||
                    !parse_i32(fields[3], ev.count) || !ev.count || ev.count > 1000000)
                    return VIME_INVALID_INPUT;
                if (!valid_field(fields[4]) || !valid_field(fields[5]) || !valid_field(fields[6]))
                    return VIME_INVALID_INPUT;
                std::u32string key_scalars;
                if (!decode(fields[4], key_scalars) || key_scalars.size() > max_input)
                    return VIME_INVALID_INPUT;
                ++total;
                if (check_exclusions &&
                    (ev.language == 1 ? learning_excluded_zh(fields[6]) : learning_exclusions.matches(fields[6])))
                    continue;
                if (ev.language == 21 && prediction_blocklist_ko.matches(fields[6])) continue;
                rows.push_back({std::string(fields[4]), std::string(fields[5]), std::string(fields[6])});
                events.push_back(ev);
            }
            for (size_t i = 0; i < rows.size(); ++i) {
                events[i].keys = rows[i].keys.c_str();
                events[i].reading = rows[i].reading.c_str();
                events[i].text = rows[i].text.c_str();
            }
            uint32_t applied = 0;
            if (!events.empty()) {
                if (!store_path.empty()) {
                    Personal disk(store_path);
                    if (disk.open() != VIME_OK) return VIME_CORRUPT_STORE;
                    if (auto res = disk.apply(events, applied, 0, 0, nullptr, Personal::Mode::Snapshot); res != VIME_OK)
                        return res;
                    if (!private_input) {
                        if (store) {
                            *store->data = std::move(disk);
                            vime_session_set_store(s, store.get());
                        } else {
                            vime_store *opened = nullptr;
                            if (vime_store_open(store_path.c_str(), &opened) == VIME_OK) {
                                store.reset(opened);
                                vime_session_set_store(s, store.get());
                            }
                        }
                    }
                } else if (store && !private_input) {
                    if (auto res = store->data->apply(events, applied, 0, 0, nullptr, Personal::Mode::Snapshot); res != VIME_OK)
                        return res;
                    vime_session_set_store(s, store.get());
                } else if (private_input) {
                    return VIME_UNSUPPORTED;
                } else {
                    return VIME_UNSUPPORTED;
                }
            }
            const uint32_t skipped = total - applied;
            edits.fields += ",\"imported\":" + std::to_string(applied) + ",\"skipped\":" + std::to_string(skipped);
            return VIME_OK;
        }
        if (cmd == "emojiTones") {
            // Lines of `base TAB toned`.
            emoji_tones.clear();
            for (std::string_view rest = text; !rest.empty();) {
                auto end = rest.find('\n');
                auto line = rest.substr(0, end);
                rest = end == rest.npos ? std::string_view{} : rest.substr(end + 1);
                if (auto tab = line.find('\t'); tab != line.npos && tab && tab + 1 < line.size())
                    emoji_tones[std::string(line.substr(0, tab))] = std::string(line.substr(tab + 1));
            }
            return VIME_OK;
        }
        if (cmd == "setSuggestions") {
            // The client's model reorders the next-word list, one word a
            // line. A list that has moved on since is not replaced.
            if (private_input || !(preferences & VIME_PREF_SUGGESTIONS) || composing() || active() > 1 || ui_language() == 3)
                return VIME_UNSUPPORTED;
            if (suggestions_blocked_for_anchor) {
                next_suggestions.clear();
                suggestion_revision = 0;
                return VIME_OK;
            }
            if (!revision || !suggestion_revision || revision != suggestion_revision) return VIME_STALE;
            if (active() == 0 && !inserted.empty() && !chinese_tail.ends_with(inserted))
                chinese_tail = context_tail(chinese_tail + inserted);
            const auto tail_ctx = context_tail(active() == 0 ? chinese_tail : context_tail(left_context));
            if (prediction_blocked(tail_ctx) || learning_excluded(tail_ctx)) {
                suggestions_blocked_for_anchor = true;
                next_suggestions.clear();
                suggestion_revision = 0;
                return VIME_OK;
            }
            const uint32_t out_script = active() == 0 ? suggestion_script(chinese) : uint32_t(VIME_ORIGINAL);
            std::vector<std::string> words;
            for (std::string_view rest = text; !rest.empty() && words.size() < 12;) {
                auto end = rest.find('\n');
                std::string word(rest.substr(0, end));
                rest = end == rest.npos ? std::string_view{} : rest.substr(end + 1);
                if (word.empty() || suggestion_blocked(word, tail_ctx)) continue;
                if (out_script != VIME_ORIGINAL) word = convert_script(dict.get(), word, out_script);
                if (word.empty() || suggestion_blocked(word, tail_ctx) ||
                    std::find(words.begin(), words.end(), word) != words.end())
                    continue;
                words.push_back(std::move(word));
            }
            next_suggestions = std::move(words);
            suggestion_revision = next_suggestions.empty() ? 0 : new_candidate_revision();
            return VIME_OK;
        }
        if (cmd == "dismissSuggestions") {
            next_suggestions.clear();
            suggestion_revision = 0;
            last_reading.clear();
            commit_matches = false;
            suppress_english = false;
            if (active() == 3) reset();
            return VIME_OK;
        }
        if (cmd == "selectionFallback") {
            if (private_input) {
                selection_fallback = {};
                return VIME_UNSUPPORTED;
            }
            // What the platform read a selection as (Android: ICU's
            // simplified text and pinyin), for the next selectionReading.
            const std::string_view both(text);
            const auto tab = both.find('\t');
            selection_fallback = {std::string(both.substr(0, tab)),
                                  tab == both.npos ? std::string{} : std::string(both.substr(tab + 1))};
            return VIME_OK;
        }
        if (cmd == "selectionReading") {
            auto fallback = std::exchange(selection_fallback, {});
            if (private_input || composing() || active() > 1) return VIME_UNSUPPORTED;
            auto [surface, reading] = selection_reading(s, text);
            // The dictionary does not know it: the platform's simplified
            // text, then its pinyin. The original stays what was selected.
            if (reading.empty() && active() == 0 && !fallback.first.empty())
                std::tie(surface, reading) = selection_reading(s, fallback.first.c_str());
            std::string spelled;
            if (reading.empty() && active() == 0 && !fallback.second.empty()) {
                auto plain_latin = [](char32_t cp) -> char {
                    switch (cp) {
                    case 0x0100: case 0x0101: case 0x00C1: case 0x00E1:
                    case 0x01CD: case 0x01CE: case 0x00C0: case 0x00E0: return 'a';
                    case 0x0112: case 0x0113: case 0x00C9: case 0x00E9:
                    case 0x011A: case 0x011B: case 0x00C8: case 0x00E8:
                    case 0x00CA: case 0x00EA: case 0x1EBE: case 0x1EBF:
                    case 0x1EC0: case 0x1EC1: return 'e';
                    case 0x012A: case 0x012B: case 0x00CD: case 0x00ED:
                    case 0x01CF: case 0x01D0: case 0x00CC: case 0x00EC: return 'i';
                    case 0x014C: case 0x014D: case 0x00D3: case 0x00F3:
                    case 0x01D1: case 0x01D2: case 0x00D2: case 0x00F2: return 'o';
                    case 0x016A: case 0x016B: case 0x00DA: case 0x00FA:
                    case 0x01D3: case 0x01D4: case 0x00D9: case 0x00F9: return 'u';
                    case 0x00DC: case 0x00FC: case 0x01D5: case 0x01D6:
                    case 0x01D7: case 0x01D8: case 0x01D9: case 0x01DA:
                    case 0x01DB: case 0x01DC: return 'v';
                    case 0x0143: case 0x0144: case 0x0147: case 0x0148:
                    case 0x01F8: case 0x01F9: return 'n';
                    case 0x1E3E: case 0x1E3F: return 'm';
                    default: return 0;
                    }
                };
                std::u32string chars;
                if (decode(fallback.second, chars)) {
                    for (char32_t c : chars) {
                        if (c == 0x0308) {
                            if (!spelled.empty() && spelled.back() == 'u') spelled.back() = 'v';
                            else { spelled.clear(); break; }
                            continue;
                        }
                        if (c == 0x0300 || c == 0x0301 || c == 0x0302 || c == 0x0304 || c == 0x030C) continue;
                        if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
                        if (c >= 'a' && c <= 'z') spelled += char(c);
                        else if (char mapped = plain_latin(c)) spelled += mapped;
                        else if (c == ' ' || c == '\'' || c == U'’') {
                            if (!spelled.empty() && spelled.back() != '\'') spelled += '\'';
                        } else {
                            spelled.clear();
                            break;
                        }
                    }
                }
                while (!spelled.empty() && spelled.back() == '\'') spelled.pop_back();
                if (!spelled.empty()) {
                    reading = spelled;
                    std::replace(reading.begin(), reading.end(), '\'', ' ');
                    surface.clear();
                }
            }
            if (reading.empty()) return VIME_INVALID_INPUT;
            if (value) {
                auto status = prepare();
                if (status != VIME_OK) return status;
                status = active() == 1 ? vime_type(s, reading.c_str(), reading.size()) :
                         surface.empty() ? vime_type(s, spelled.c_str(), spelled.size()) :
                                             vime_reconvert(s, surface.c_str());
                if (status != VIME_OK) return status;
                original_selection = text;
                reconverted = true;
                commit_matches = false;
                receipt = 0;
                inserted.clear();
                highlighted.reset();
            }
            edits.fields = ",\"reading\":" + quote(reading);
            return VIME_OK;
        }
        if (cmd == "restoreSelection") {
            if (!composing() || original_selection.empty() || original_selection != text) return VIME_STALE;
            edits.insert(original_selection);
            reset();
            return VIME_OK;
        }
        if (cmd == "setExpanded") {
            expanded = value != 0;
            if (!value) grid_count = 0;
            return VIME_OK;
        }
        if (cmd == "selectExpanded") {
            if (uint32_t(value) >= grid_count || (revision && revision != grid_revision)) return VIME_STALE;
            auto status = select(uint32_t(value), grid_revision, edits, true);
            if (status == VIME_OK && english_overlay && !composing() && !tail.active())
                return enter_english_session();
            return status;
        }
        if (cmd == "candidateActions" || cmd == "chooseCharacter" || cmd == "forgetCandidate") {
            auto status = menu(cmd, uint32_t(value), text, revision, edits);
            if (status == VIME_OK && english_overlay && !composing() && !tail.active())
                return enter_english_session();
            return status;
        }
        if (cmd == "nextWordScores") {
            // Japanese next-word history for the client's model: words the
            // user chose after this sentence, and the user's evidence for
            // each listed word (one a line), both as score units.
            if (active() != 1) return VIME_UNSUPPORTED;
            const auto context = private_input ? std::string{} : sentence_context(left_context);
            const double now = now_seconds();
            std::string remembered, scores;
            for (const auto &word : next_words.remembered(context, now)) add(remembered, quote(word));
            std::vector<std::string> listed;
            for (std::string_view rest = text; !rest.empty();) {
                auto end = rest.find('\n');
                std::string word(rest.substr(0, end));
                rest = end == rest.npos ? std::string_view{} : rest.substr(end + 1);
                if (!word.empty() && std::find(listed.begin(), listed.end(), word) == listed.end())
                    listed.push_back(std::move(word));
            }
            for (auto &word : next_words.known(context, now))
                if (std::find(listed.begin(), listed.end(), word) == listed.end()) listed.push_back(std::move(word));
            for (const auto &word : listed) {
                char number[32];
                std::snprintf(number, sizeof number, "%.4f", next_words.score(context, word, now));
                add(scores, "{\"text\":" + quote(word) + ",\"score\":" + number + "}");
            }
            edits.fields = ",\"remembered\":[" + remembered + "],\"scores\":[" + scores + "]";
            return VIME_OK;
        }
        if (cmd == "emojiSearch") return search(text, edits);
        if (cmd == "englishWord" || cmd == "contraction") {
            if (cmd == "englishWord") {
                auto hints = word_hints(s, text);
                std::string words, symbols;
                std::vector<std::string> seen_emoji;
                for (auto &word : hints.completions) add(words, quote(word));
                for (auto &symbol : hints.emoji) {
                    if (auto it = emoji_tones.find(symbol); it != emoji_tones.end()) symbol = it->second;
                    if (!hidden(symbol) && std::find(seen_emoji.begin(), seen_emoji.end(), symbol) == seen_emoji.end()) {
                        seen_emoji.push_back(symbol);
                        add(symbols, quote(symbol));
                    }
                }
                edits.fields = ",\"completions\":[" + words + "],\"emoji\":[" + symbols + "]";
            }
            auto fixed = contraction(text);
            if (!fixed.empty()) edits.fields += ",\"contraction\":" + quote(fixed);
            return VIME_OK;
        }
        if (cmd == "hostChanged" || cmd == "setLeftContext") {
            if (cmd == "hostChanged") {
                chinese_tail.clear();
                next_suggestions.clear();
                if (pending_learning(s)) learning_suppressed = true;
            }
            if (cmd == "setLeftContext") {
                left_context = private_input ? std::string{} : std::string(text);
                if (active() == 0 && (preferences & VIME_PREF_SUGGESTIONS)) {
                    std::string_view before(left_context);
                    std::string_view preedit(vime_preedit(s));
                    if (before.ends_with(preedit)) before.remove_suffix(preedit.size());
                    chinese_tail = context_tail(before);
                }
            }
            commit_matches = !last_reading.empty() && receipt && !inserted.empty() && !composing() &&
                             std::string_view(text).ends_with(inserted);
            if (!commit_matches) {
                last_reading.clear();
                overlay_undo_raw.clear();
            }
            if (punctuation >= 0 && !std::string_view(text).ends_with(".,?!"[punctuation])) {
                tap_time.reset();
                punctuation = -1;
            }
            // A delayed completion must never delete a different word.
            if (active() == 3 && !std::string_view(text).ends_with(vime_direct_prefix(s))) reset();
            return VIME_OK;
        }
        if (cmd == "privateInput") return privacy(value != 0);
        if (cmd == "acknowledge") return acknowledge(text, revision);
        if (cmd == "handleMemoryPressure" || cmd == "releaseInactiveResources") {
            if (cmd == "releaseInactiveResources") in_field = false;
            sent_message.forget();
            vime_trim(s);
            return VIME_OK;
        }
        if (active() == 2 && cmd == "cheonjiinNext") {
            if (!composing() && punctuation < 0) add(edits.items, "{\"move\":1}");
            tap_time.reset();
            punctuation = -1;
            return VIME_OK;
        }
        if (active() == 2 && cmd == "cheonjiinPunctuation") {
            auto now = Clock::now();
            if (punctuation >= 0 && tap_time && now - *tap_time < std::chrono::seconds(1)) {
                edits.remove(1);
                punctuation = (punctuation + 1) % 4;
            } else {
                confirm(edits);
                punctuation = 0;
            }
            edits.insert(std::string_view(".,?!").substr(punctuation, 1));
            clear_post_commit_state();
            tap_time = now;
            return VIME_OK;
        }
        if (cmd != "cheonjiin" || punctuation >= 0) tap_time.reset();
        punctuation = -1;
        if (cmd != "kana" && cmd != "kanaUndo" && cmd != "kanaAdvance") pad.last = -1;
        if (cmd == "startInput" || cmd == "clearComposition") {
            if (cmd == "startInput") {
                in_field = true;
                left_context.clear();
                suppress_english = false;
            }
            calibration.clear();
            if (english_overlay) {
                auto status = enter_english_session();
                if (status != VIME_OK) return status;
            }
            if (cmd == "startInput" && !private_input) {
                auto status = privacy(true);
                if (status != VIME_OK) return status;
            } else reset();
            sync_date(session.get(), layout);
            return apply_scheme();
        }
        if (cmd == "setMode") return change(value, extra, false, edits);
        if (cmd == "toggleEnglish") {
            suppress_english = false;
            if (english_overlay) {
                commit_overlay_raw(edits);
                return VIME_OK;
            }
            if (layout == VIME_ENGLISH)
                return change(language, language == 2 ? korean : language ? 0 : chinese, false, edits);
            if ((language == 0 || language == 1) && (composing() || tail.active())) {
                english_overlay = true;
                next_suggestions.clear();
                suggestion_revision = 0;
                last_reading.clear();
                overlay_undo_raw.clear();
                commit_matches = false;
                return VIME_OK;
            }
            return change(language, language == 2 ? korean : language ? 0 : chinese, true, edits);
        }
        if (cmd == "select") {
            auto status = select(uint32_t(value), revision, edits, true);
            if (status == VIME_OK && english_overlay && !composing() && !tail.active())
                return enter_english_session();
            return status;
        }
        if (cmd == "backspace" && (preferences & VIME_PREF_UNDO_CONVERSION) &&
            active() == 1 && commit_matches && receipt && !last_reading.empty() && !composing()) cmd = "reconvertCommit";
        if (cmd == "reconvertCommit") {
            if (!commit_matches || active() != 1 || !receipt || last_reading.empty() || composing()) return VIME_STALE;
            revision = receipt;
            text = inserted.c_str();
        }
        if (cmd == "restore" || cmd == "reconvertCommit") {
            if (!receipt || revision != receipt || inserted != text) return VIME_STALE;
            std::string prev_inserted = inserted;
            if (!overlay_undo_raw.empty()) {
                std::string raw_to_restore = std::move(overlay_undo_raw);
                overlay_undo_raw.clear();
                std::u32string chars_to_restore;
                vime_reset(s);
                if (decode(raw_to_restore, chars_to_restore)) {
                    for (char32_t ch : chars_to_restore) {
                        auto step = encode(std::u32string_view(&ch, 1));
                        auto status = vime_type(s, step.data(), step.size());
                        if (status != VIME_OK) return status;
                    }
                } else {
                    auto status = vime_type(s, raw_to_restore.data(), raw_to_restore.size());
                    if (status != VIME_OK) return status;
                }
            } else {
                auto status = vime_restore(s, revision, decoder_commit.c_str());
                if (status != VIME_OK) return status;
            }
            if (active() == 3) edits.direct(s);
            else {
                std::u32string chars;
                decode(prev_inserted, chars);
                edits.remove(chars.size());
            }
            receipt = 0;
            inserted.clear();
            chinese_tail.clear();
            decoder_commit.clear();
            last_reading.clear();
            overlay_undo_raw.clear();
            commit_matches = false;
            next_suggestions.clear();
            suggestion_revision = 0;
            if (converts_live() && !prev_inserted.empty()) {
                if (auto reading = japanese_finalized_kana(s); !reading.empty())
                    live_surfaces[std::move(reading)] = std::move(prev_inserted);
            }
            return VIME_OK;
        }
        if (cmd == "space" || cmd == "spaceAlternate") {
            suppress_english = false;
            if (!composing()) {
                reset();
                const bool wide = (ui_language() == 1 && (preferences & VIME_PREF_WIDE_SPACE)) != (cmd == "spaceAlternate");
                edits.insert(wide ? "　" : " ");
                return VIME_OK;
            }
            if (active() == 2) return commit_korean(edits, true);
            if (tail.active()) {
                auto status = select(0, 0, edits);
                if (status == VIME_OK && english_overlay && !composing() && !tail.active())
                    return enter_english_session();
                return status;
            }
            uint64_t display_rev = 0;
            auto items = build_display(60u, display_rev);
            auto n = uint32_t(items.size());
            if (active() == 1 && english_overlay) {
                auto status = n ? select(highlighted.value_or(0), 0, edits) : (confirm(edits), VIME_OK);
                if (status == VIME_OK && !composing() && !tail.active()) return enter_english_session();
                return status;
            }
            if (active() == 1 && n) {
                vime_rank_freeze(s);
                // Live conversion already shows the first choice only when it
                // is an eligible whole-reading live candidate in full range.
                const bool live_on_screen = converts_live() && !ranged(s) &&
                                            is_live_candidate(items[0], japanese_input_keys(s));
                highlighted = highlighted ? (*highlighted + 1) % n : live_on_screen && n > 1 ? 1u : 0u;
                return VIME_OK;
            }
            if (n) {
                auto status = select(0, 0, edits);
                if (status == VIME_OK && english_overlay && !composing() && !tail.active())
                    return enter_english_session();
                return status;
            }
            if (!english_overlay && (layout == VIME_CANGJIE || layout == VIME_QUICK || layout == VIME_WUBI))
                return VIME_OK;
            confirm(edits);
            if (english_overlay && !composing() && !tail.active()) return enter_english_session();
            return VIME_OK;
        }
        if (cmd == "enter") {
            suppress_english = false;
            if (active() == 2 && composing()) {
                auto status = commit_korean(edits, false);
                if (status != VIME_OK) return status;
                add(edits.items, "{\"return\":true}");
            } else if (!composing()) {
                reset();
                add(edits.items, "{\"return\":true}");
            } else if (active() == 0) {
                edits.insert(chinese_typed_commit(s));
                const bool held_en = english_overlay;
                reset();
                if (held_en) return enter_english_session();
            } else if (active() == 1 && english_overlay) {
                confirm(edits);
                if (!composing() && !tail.active()) return enter_english_session();
            } else if (active() == 1) {
                return commit_japanese_unit(edits);
            } else confirm(edits);
            return VIME_OK;
        }
        if (cmd == "confirmUnit") {
            if (!composing() && !tail.active()) return VIME_OK;
            if (active() == 1 && !english_overlay && !tail.active()) return commit_japanese_unit(edits);
            confirm(edits);
            if (english_overlay && !composing() && !tail.active()) return enter_english_session();
            return VIME_OK;
        }
        if (cmd == "confirm" || cmd == "insertLiteral") {
            confirm(edits);
            if (cmd == "insertLiteral") {
                edits.insert(text);
                clear_post_commit_state();
            }
            if (english_overlay && !composing() && !tail.active()) return enter_english_session();
            return VIME_OK;
        }
        // Deleting during a conversion returns to the reading, as the old
        // session did; the next delete edits the kana.
        if (cmd == "backspace" && active() == 1 && highlighted && composing() && !tail.active()) {
            highlighted.reset();
            return VIME_OK;
        }
        if ((cmd == "kanaModifier" || cmd == "kanaUndo") && active() == 1 && highlighted &&
            !english_overlay && composing() && !tail.active()) {
            return VIME_OK;
        }
        if ((cmd == "type" || cmd == "kana") && active() == 1 && highlighted &&
            !english_overlay && composing() && !tail.active()) {
            if (cmd == "kana") pad.last = -1;
            auto status = select(*highlighted, 0, edits);
            if (status != VIME_OK) return status;
        }
        highlighted.reset();
        if (cmd != "backspace") {
            last_zh_commit_key.clear();
            last_zh_commit_text.clear();
        }
        if (cmd == "type" || cmd == "backspace" || cmd == "kana" || cmd == "kanaModifier" ||
            cmd == "replaceLastKana") {
            next_suggestions.clear();
            // The reconverted original stays until the input ends, as the
            // old keyboard kept its 原文 button while still composing.
            reconverted = false;
            last_reading.clear();
            overlay_undo_raw.clear();
            commit_matches = false;
        }
        if (cmd == "type") {
            if (english_overlay) {
                commit_overlay_raw(edits);
                auto status = enter_english_session();
                if (status != VIME_OK) return status;
                suppress_english = is_english_word_text(text);
                if (suppress_english) {
                    edits.insert(text);
                    return VIME_OK;
                }
            }
            if (!english_overlay && active() == 2 && layout == VIME_CHEONJIIN) {
                auto status = change(2, 0, false, edits);
                if (status != VIME_OK) return status;
                s = session.get();
            }
            return type(text, edits);
        }
        if (cmd == "replaceLastKana") return replace_last_kana(text);
        if (cmd == "backspace") {
            if (tail.active()) {
                tail.keys.pop_back();
                tail.revision = refresh_candidates(s);
                grid_count = 0;
                return VIME_OK;
            }
            if (active() == 1 && ranged(s)) vime_set_range(s, 0);
            const bool was_pinyin_raw = shows_pinyin_letters(s);
            if (was_pinyin_raw || shows_mixed_english_letters(s)) {
                std::u32string chars;
                if (decode(japanese_all_raw_keys(s), chars) && chars.size() > 1) {
                    chars.pop_back();
                    auto status = retype(chars);
                    if (status == VIME_OK && was_pinyin_raw) pinyin_letters_latched = true;
                    return status;
                }
            }
            if (layout == VIME_ZH && !leading.applied_input.empty() && caret_at_end(s) &&
                leading.applied_input == vime_chinese_keys(s)) {
                const auto status = replace_pinyin(s, leading.base_input, {});
                if (status == VIME_OK) clear_host_state();
                return status;
            }
            if (extra == 1 && active() == 0 && layout == VIME_NINE_KEY && !tail.active() && composing() &&
                backspace_nine_key_tail(s) == VIME_OK)
                return VIME_OK;
            auto status = vime_backspace(s);
            if (status == VIME_OK && !composing()) pinyin_letters_latched = false;
            if (status == VIME_OUT_OF_RANGE && active() == 0 && composing()) return VIME_OK;
            if (status == VIME_OUT_OF_RANGE && !composing()) {
                if (active() == 0 && !private_input && !last_zh_commit_text.empty()) {
                    record_negative(last_zh_commit_key, last_zh_commit_text, 1.2);
                    last_zh_commit_key.clear();
                    last_zh_commit_text.clear();
                }
                chinese_tail.clear();
                edits.remove(1);
                return VIME_OK;
            }
            if (status == VIME_OK && active() == 3) edits.direct(s);
            if (status == VIME_OK && english_overlay && !composing() && !tail.active())
                return enter_english_session();
            return status;
        }
        if (cmd == "moveCaret" || cmd == "setCaret") {
            // Offsets count the gaps the frame shows between syllables.
            auto offset = uint32_t(std::max(0, value));
            const auto gaps = pinyin_gaps();
            uint32_t before = 0;
            for (size_t i = 0; i < gaps.size() && gaps[i] + i < offset; ++i) ++before;
            return vime_set_caret(s, offset - before);
        }
        if (cmd == "adjustRange") return adjust_range(s, value);
        if (cmd == "setRange") return vime_set_range(s, uint32_t(value));
        if (cmd == "calendarFormat") {
            auto spec = std::string_view(text);
            const auto split = spec.find('/');
            if (split == spec.npos || (extra != 0 && extra != 1) || value < -86400 || value > 86400)
                return VIME_INVALID_ARGUMENT;
            auto date = spec.substr(0, split), time = spec.substr(split + 1);
            if ((date != "chinese" && date != "hyphen" && date != "slash") ||
                (time != "colon" && time != "chinese")) return VIME_INVALID_ARGUMENT;
            set_special_options(this, std::string(date), std::string(time), extra != 0, value);
            return VIME_OK;
        }
        if (cmd == "setDate") {
            if (value == 0) {
                if (explicit_date && layout == VIME_ZH && composing() && !tail.active())
                    refresh_candidates(s);
                explicit_date = false;
                special_options.fixed_date = 0;
                sync_date(s, layout);
                return VIME_OK;
            }
            if (value < 0 || !valid_date(uint32_t(value))) return VIME_INVALID_ARGUMENT;
            if (layout == VIME_JA || layout == VIME_ROMAJI) {
                auto status = vime_set_date(s, uint32_t(value));
                if (status != VIME_OK) return status;
            }
            if (special_options.fixed_date != uint32_t(value) && layout == VIME_ZH && composing() && !tail.active())
                refresh_candidates(s);
            explicit_date = true;
            special_options.fixed_date = uint32_t(value);
            return VIME_OK;
        }
        if (cmd == "chooseSyllable") {
            if (layout == VIME_ZH && *text) {
                refresh_leading();
                const std::string_view chosen_syllable(text);
                const bool is_exact = std::find(leading.exact.begin(), leading.exact.end(), chosen_syllable) != leading.exact.end();
                const bool is_corr = !is_exact &&
                    std::find(leading.corrections.begin(), leading.corrections.end(), chosen_syllable) != leading.corrections.end();
                if (is_exact || (is_corr && !leading.anchor.empty())) {
                    std::string chosen_prefix, open_ascii;
                    open_chinese_pinyin(s, chosen_prefix, open_ascii);
                    const size_t replace_len = is_exact ? chosen_syllable.size() : leading.anchor.size();
                    const std::string next_input = pinyin::replace_leading(leading.base_input, replace_len, chosen_syllable);
                    LeadingColumn saved = leading;
                    saved.picked = std::string(chosen_syllable);
                    saved.applied_input = next_input;
                    auto status = replace_pinyin(s, next_input, chosen_syllable);
                    if (status != VIME_OK) return status;
                    if (!chosen_prefix.empty()) edits.insert(chosen_prefix);
                    clear_host_state();
                    leading = std::move(saved);
                    return VIME_OK;
                }
            }
            // Nine-key lists readings for the first unlocked digit, not
            // the start of the composition. Keep previously picked segments.
            if (layout == VIME_NINE_KEY) return vime_lock_next(s, text);
            return vime_lock_syllable(s, text);
        }
        if (cmd == "lockNext") return vime_lock_next(s, text);
        if (cmd == "setLiveConversion") {
            live = value != 0;
            preferences = live ? preferences | VIME_PREF_LIVE : preferences & ~VIME_PREF_LIVE;
            return VIME_OK;
        }
        if (cmd == "togglePrimaryVariant" && ui_language() == 3) {
            suppress_english = false;
            if (language != 1) return VIME_OK;
            if (english_overlay) {
                commit_overlay_raw(edits);
                return VIME_OK;
            }
            return change(language, 0, false, edits);
        }
        if (cmd == "togglePrimaryVariant" && active() == 0)
            return configure(preferences ^ script_bit(chinese));
        if (cmd == "togglePrimaryVariant" && active() == 1) {
            katakana_mode = !katakana_mode;
            highlighted.reset();
            return VIME_OK;
        }
        if (cmd == "kana" || cmd == "kanaModifier" || cmd == "kanaUndo")
            return kana(cmd, value, extra, edits);
        if (cmd == "kanaAdvance") {
            // →: ends an open toggle; with none and nothing composing, it
            // moves the caret right, as the old pad did.
            const bool toggled = pad.last >= 0;
            pad.last = -1;
            if (!toggled && !composing()) add(edits.items, "{\"move\":1}");
            return VIME_OK;
        }
        if (cmd == "kanaPunctuation" && value >= 0 && value < 5) {
            confirm(edits);
            edits.insert(value < 2 ? punctuation_mark(1, preferences, value == 1) :
                         encode(std::u32string_view(U"？！…").substr(value - 2, 1)));
            clear_post_commit_state();
            return VIME_OK;
        }
        if (cmd == "cheonjiin" && active() == 2) {
            auto status = change(2, 1, false, edits);
            if (status != VIME_OK) return status;
            auto now = Clock::now();
            bool cycle = tap_time && now - *tap_time < std::chrono::seconds(1);
            status = vime_tap(session.get(), text, cycle ? 0 : 1000);
            if (status == VIME_OK) tap_time = now;
            return status;
        }
        return VIME_UNSUPPORTED;
    }

    const char *state(const Edits &edits, vime_status status, uint32_t grid_limit) {
        auto *s = session.get();
        const uint32_t max_items = grid_limit ? grid_limit : 60u;
        uint32_t n = 0;
        std::string choices, syllables, corrected_syllables;
        std::string display = active() == 1 && katakana_mode ? katakana_of(vime_preedit(s)) :
            active() == 0 && (layout == VIME_CANGJIE || layout == VIME_QUICK) ? cangjie_display(vime_preedit(s)) :
            std::string(vime_preedit(s));
        uint64_t revision = 0;
        const uint32_t ja_keys = active() == 1 ? japanese_input_keys(s) : 0;
        bool live_shown = false;
        if (!tail.active() && (composing() || active() == 3)) {
            auto items = build_display(max_items, revision);
            const bool show_pinyin_raw = shows_pinyin_letters(s, &items);
            if (show_pinyin_raw) pinyin_letters_latched = true;
            const bool show_raw = show_pinyin_raw || shows_mixed_english_letters(s);
            const auto menu_open = active() == 0 ? chinese_open_keys(s) : 0;
            std::u32string menu_chars;
            for (uint32_t idx = 0; idx < items.size(); ++idx) {
                const auto &entry = items[idx];
                std::string item = "{\"text\":" + quote(entry.text) + ",\"reading\":" + quote(entry.reading)
                    + ",\"consumed\":" + std::to_string(entry.consumed) + ",\"flags\":" + std::to_string(entry.flags);
                // The strip and grid already have these items. Avoid a full host
                // round trip per button just to enable long press / VoiceOver.
                menu_characters(entry, menu_chars, menu_open);
                if (!menu_chars.empty()) item += ",\"canSplit\":true";
                if (!entry.overlay && (entry.flags & VIME_LEARNED)) {
                    vime_candidate original{};
                    if (vime_candidate_at(s, entry.native_index, &original) == VIME_OK)
                        item += ",\"forgetText\":" + quote(original.text);
                }
                if (entry.flags & VIME_SPELLING) item += ",\"correction\":true";
                if (entry.flags & VIME_COMPLETION) item += ",\"suggestion\":true";
                if (entry.is_emoji) item += ",\"emoji\":true";
                if (entry.flags & VIME_CALENDAR) item += ",\"special\":true";
                if (active() == 0) {
                    if (!entry.genuine.empty()) item += ",\"genuine\":" + quote(entry.genuine);
                    if (entry.is_sentence) item += ",\"sentence\":true";
                    if (entry.generated) item += ",\"generated\":true";
                    if (entry.flags & (VIME_LEARNED | VIME_REGISTERED | VIME_SHORTCUT)) item += ",\"userPhrase\":true";
                }
                if (!entry.hint.empty()) item += ",\"hint\":" + quote(entry.hint);
                else if ((entry.flags & VIME_SPELLING) && (preferences & VIME_PREF_SPELLING) && active() == 0)
                    item += ",\"hint\":" + quote(entry.reading);
                if (!entry.note.empty()) item += ",\"note\":" + quote(entry.note);
                if (!entry.ruby.empty()) item += ",\"ruby\":" + quote(entry.ruby);
                if (!entry.orig_reading.empty()) item += ",\"originalReading\":" + quote(entry.orig_reading);
                if (!entry.sugg_reading.empty()) item += ",\"suggestedReading\":" + quote(entry.sugg_reading);
                if (entry.corr_meta) {
                    item += ",\"correctionKind\":" + quote(entry.corr_meta->kind);
                    if (!entry.corr_meta->roman.empty())
                        item += ",\"correctedRoman\":" + quote(entry.corr_meta->roman);
                    item += ",\"correctionOffset\":" + std::to_string(entry.corr_meta->range_offset)
                        + ",\"correctionLength\":" + std::to_string(entry.corr_meta->range_length);
                    if (entry.corr_meta->roman_unit) item += ",\"correctionRomanUnit\":true";
                    char cost_buf[32];
                    std::snprintf(cost_buf, sizeof(cost_buf), "%.4g", entry.corr_meta->error_cost);
                    item += ",\"correctionCost\":" + std::string(cost_buf);
                }
                const bool can_live = idx == 0 && !show_raw && converts_live();
                const bool shown = highlighted ? *highlighted == idx :
                    can_live && (ranged(s) || is_live_candidate(entry, ja_keys));
                if (shown) {
                    if (highlighted || ranged(s)) {
                        if (highlighted && show_pinyin_raw && active() == 1 && !entry.overlay) {
                            std::u32string raw_chars;
                            decode(japanese_all_raw_keys(s), raw_chars);
                            const std::string ascii_suffix = entry.consumed < raw_chars.size()
                                ? encode(std::u32string_view(raw_chars).substr(entry.consumed)) : std::string{};
                            display = entry.text + ascii_suffix;
                        } else {
                            display = entry.text + (entry.overlay ? "" : active() == 1 ? typed_kana(kana_suffix(s, entry.consumed))
                                                                                       : kana_suffix(s, entry.consumed));
                        }
                    } else {
                        live_shown = true;
                        display = entry.text;
                        if (auto settled = japanese_finalized_kana(s); !settled.empty()) {
                            if (live_surfaces.size() >= 128) live_surfaces.clear();
                            live_surfaces[std::move(settled)] = entry.text;
                        }
                    }
                    if (highlighted) item += ",\"selected\":true";
                }
                add(choices, item + '}');
                ++n;
            }
            if (!show_raw && converts_live() && !highlighted && !ranged(s) && !live_shown) {
                if (auto fb = resolve_live_fallback(s, false); !fb.empty()) display = std::move(fb);
            } else if (show_raw && !highlighted) {
                display = japanese_all_raw_keys(s);
            }
        } else if (!tail.active() && !composing() && (suggestion_revision != 0 || !next_suggestions.empty())) {
            revision = suggestion_revision;
            for (const auto &word : next_suggestions) {
                if (n >= max_items) break;
                std::string replace;
                if (auto it = suggestion_replaces.find(word); it != suggestion_replaces.end())
                    replace = ",\"replace\":" + quote(it->second);
                add(choices, "{\"text\":" + quote(word) + ",\"reading\":\"\",\"consumed\":0,\"flags\":"
                    + std::to_string(VIME_COMPLETION) + ",\"suggestion\":true" + replace + "}");
                ++n;
            }
        }
        std::string current_syllable;
        const char *locked = vime_locked_syllable(s);
        if (tail.active()) {
            display = tail.display(s);
            revision = tail.revision;
            for (auto &value : tail.choices(s, traditional)) {
                if (grid_limit && n >= grid_limit) break;
                add(choices, "{\"text\":" + quote(value) + ",\"reading\":\"\",\"consumed\":0,\"flags\":"
                    + std::to_string(VIME_LITERAL) + (tail.amount ? ",\"special\":true" : "") + "}");
                ++n;
            }
        } else if (layout == VIME_ZH) {
            refresh_leading();
            for (const auto &item : leading.exact) add(syllables, quote(item));
            for (const auto &item : leading.corrections) {
                add(syllables, quote(item));
                add(corrected_syllables, quote(item));
            }
            if (!leading.picked.empty()) current_syllable = leading.picked;
            else if (locked) current_syllable = locked;
            else current_syllable = leading.anchor;
        } else if (layout == VIME_NINE_KEY) {
            std::vector<std::string> options;
            vime_syllables(s, [](void *out, const char *, const char *reading, uint32_t) {
                static_cast<std::vector<std::string> *>(out)->emplace_back(reading);
            }, &options);
            if (!options.empty()) {
                // Use the first open syllable of the preferred reading. The
                // locked prefix itself is no longer a choice in this column.
                vime_candidate first{};
                if (vime_candidate_at(s, 0, &first) == VIME_OK) {
                    std::string_view reading(first.reading);
                    if (locked) {
                        std::string_view rem_locks(locked);
                        while (!rem_locks.empty() && !reading.empty()) {
                            while (!reading.empty() && reading.front() == ' ') reading.remove_prefix(1);
                            const auto sp = rem_locks.find(' ');
                            const auto lk = rem_locks.substr(0, sp);
                            const auto rsp = reading.find(' ');
                            const auto rtok = reading.substr(0, rsp);
                            const bool init_only = lk.size() == 1 &&
                                                   std::string_view("aeo").find(lk[0]) == std::string_view::npos;
                            if (init_only ? rtok.starts_with(lk) : (rtok == lk))
                                reading = rsp == reading.npos ? std::string_view{} : reading.substr(rsp + 1);
                            else break;
                            if (sp == rem_locks.npos) break;
                            rem_locks.remove_prefix(sp + 1);
                        }
                    }
                    auto natural = pinyin::first_preedit_syllable(reading);
                    auto found = std::find(options.begin(), options.end(), natural);
                    if (found != options.end()) std::rotate(options.begin(), found, found + 1);
                }
                current_syllable = options.front();
                for (const auto &option : options) add(syllables, quote(option));
            }
        }
        uint32_t caret = active() == 0 && !tail.active() ? vime_caret(s) : utf16_length(display);
        if (auto gaps = pinyin_gaps(); !gaps.empty() && display == vime_preedit(s)) {
            caret += uint32_t(std::count_if(gaps.begin(), gaps.end(), [&](uint32_t g) { return g < caret; }));
            display = spaced(display, gaps);
        }
        if (active() == 0 && !held_templates.empty()) {
            const int delta = apply_held_templates(display);
            caret = uint32_t(std::max<int>(0, int(caret) + delta));
        }
        const int shown_lang = ui_language();
        response = "{\"status\":" + std::to_string(status) + ",\"edits\":[" + edits.items + "]"
            + ",\"language\":" + quote(names[shown_lang]) + ",\"chineseLayout\":"
            + quote(chinese ? language_names[layouts[chinese]] : "fullPinyin")
            + ",\"traditional\":" + (traditional && shown_lang == 0 ? "true" : "false")
            + ",\"comma\":" + quote(punctuation_mark(shown_lang, preferences, false))
            + ",\"period\":" + quote(punctuation_mark(shown_lang, preferences, true))
            + ",\"composing\":" + (composing() ? "true" : "false")
            + ",\"strip\":" + (n ? "true" : "false")
            + ",\"preedit\":" + quote(display)
            + ",\"caret\":" + std::to_string(caret)
            + ",\"revision\":" + std::to_string(revision)
            + ",\"candidates\":[" + choices + "],\"syllables\":[" + syllables + "]";
        if (suppress_english && shown_lang == 3)
            response += ",\"suppressEnglish\":true";
        if (!corrected_syllables.empty())
            response += ",\"correctedSyllables\":[" + corrected_syllables + "]";
        if (grid_limit) {
            grid_revision = revision;
            grid_count = n;
        }
        response += edits.fields;
        if (receipt && !last_reading.empty() && !composing())
            response += ",\"reconvert\":" + quote(last_reading);
        if (receipt && pending_learning(s) && !learning_suppressed)
            response += ",\"learningRevision\":" + std::to_string(receipt);
        if (active() == 1 || grid_limit) response += ",\"range\":" + quote(typed_kana(kana_range(s)));
        if (composing() || tail.active())
            response += ",\"raw\":" + quote((composing() ? session_raw_keys(s) : std::string{}) + tail.keys);
        if (active() == 0 && composing() && !tail.active()) {
            response += ",\"openRaw\":" + quote(chinese_open_raw(s));
            if (auto chosen = chinese_chosen(s); !chosen.empty()) response += ",\"chosen\":" + quote(chosen);
        }
        if (active() == 1 && composing())
            response += ",\"composition\":" + quote(typed_kana(vime_preedit(s)));
        if (!current_syllable.empty()) response += ",\"syllable\":" + quote(current_syllable);
        if (locked) response += ",\"lockedSyllables\":" + quote(locked);
        {
            std::string comp_syms;
            if (tail.accepts_dot()) comp_syms = "\".\",\"。\"";
            if (active() == 0 && layout == VIME_SHUANGPIN && composing() && !tail.active() &&
                (labels.scheme == "mspy" || labels.scheme == "sogou")) {
                if (!comp_syms.empty()) comp_syms += ',';
                comp_syms += "\";\"";
            }
            if (!comp_syms.empty()) response += ",\"compositionSymbols\":[" + comp_syms + "]";
        }
        if (shown_lang == 0) response += ",\"mode\":" + quote(traditional ? "繁" : "简");
        if (shown_lang == 1) {
            const bool converts = !(preferences & VIME_PREF_NO_JA_NUMBERS);
            response += katakana_mode ? ",\"mode\":\"ア\",\"katakana\":true,\"prolonged\":\"ー\""
                                      : ",\"mode\":\"あ\",\"prolonged\":\"ー\"";
            if (converts) {
                response += ",\"convertsNumbers\":true";
                std::u32string digits;
                if (decode(vime_preedit(s), digits)) {
                    std::string forms;
                    for (auto &form : number_forms(digits)) add(forms, quote(form));
                    if (!forms.empty()) response += ",\"numberForms\":[" + forms + "]";
                }
            }
        }
        if (composing())
            response += shown_lang == 1
                ? ",\"space\":" + quote(highlighted || live_shown ? "次候補" : "変換") + ",\"enter\":\"確定\""
                : ",\"space\":\"选词\",\"enter\":\"确认\"";
        response += '}';
        return response.c_str();
    }
};

vime_status vime::rank_input(vime_host *host, uint64_t expected, uint32_t budget_us, RankInput &out) {
    out = {};
    if (!host || !budget_us) return VIME_INVALID_ARGUMENT;
    const auto language = ranking_language(host);
    if (!language) return VIME_UNSUPPORTED;
    auto *s = host->session.get();
    vime_candidate item{};
    if (vime_candidate_at(s, 0, &item) != VIME_OK) return VIME_OUT_OF_RANGE;
    if (expected && expected != item.revision) return VIME_STALE;
    host->katakana_rank.clear_pending();
    std::string_view overlay_kata;
    if (language == VIME_JA && host->layout == VIME_ROMAJI && (host->preferences & VIME_PREF_KATAKANA) &&
        !host->katakana_english.empty() && host->composing()) {
        const auto raw = japanese_raw_keys(s);
        const auto kata = host->katakana_english.first_katakana(raw);
        const uint32_t lead_flags = vime_candidate_flags(s, item.revision, 0);
        if (!kata.empty() && !host->prediction_blocked(kata) && !host->learning_excluded(kata) &&
            KatakanaEnglishTable::is_plausible_romaji(vime_preedit(s)) && raw.size() >= 4 &&
            !vime_host::weak_katakana_lead(lead_flags, item.text)) {
            overlay_kata = kata;
        }
    }
    vime_rank_batch batch{};
    auto status = vime_rank_begin(s, overlay_kata.empty() ? 8u : 7u, budget_us, &batch);
    if (status != VIME_OK) return status;
    RankInput job;
    job.revision = batch.revision;
    job.language = language;
    if (job.language == VIME_JA) {
        job.reading = item.reading;
        std::erase(job.reading, ' ');
        job.reading = vime_host::hiragana_of(job.reading);
    }
    const bool protect_mixed = mixed_initials_lead(s);
    bool overlay_present = false;
    for (uint32_t i = 0; i < batch.count; ++i) {
        if (vime_candidate_at(s, i, &item) != VIME_OK || item.revision != batch.revision ||
            item.consumed != batch.consumed) return VIME_STALE;
        if (protect_mixed && i && (vime_candidate_flags(s, item.revision, i) & VIME_SPELLING))
            job.mixed_corrections |= 1u << i;
        if (job.language == VIME_ZH && host->traditional) {
            auto simp = convert_script(host->dict.get(), item.text, VIME_SIMPLIFIED);
            job.candidates.emplace_back(simp.empty() ? std::string(item.text) : std::move(simp));
        } else {
            if (!overlay_kata.empty() && overlay_kata == item.text) overlay_present = true;
            job.candidates.emplace_back(item.text);
        }
    }
    if (!overlay_kata.empty() && !overlay_present && job.candidates.size() < 8) {
        host->katakana_rank.pending_revision = batch.revision;
        host->katakana_rank.core_count = batch.count;
        host->katakana_rank.pending_text.assign(overlay_kata);
        job.candidates.emplace_back(overlay_kata);
    }
    out = std::move(job);
    return VIME_OK;
}

const char *vime::apply_rank(vime_host *host, uint64_t revision, std::span<const int32_t> costs) {
    if (!host || host->tail.active() || host->private_input || host->expanded || host->grid_count || host->highlighted ||
        costs.empty() || costs.size() > 8) return nullptr;
    if (host->finish_rank(revision, costs.data(), uint32_t(costs.size())) != VIME_OK)
        return nullptr;
    return host->state({}, VIME_OK, 0);
}

void vime::observe_document(vime_host *host, std::string id, std::string before, std::string after,
                            bool own_deletion) {
    if (!host) return;
    if (host->private_input || before.size() > 1024 || after.size() > 1024 || id.size() > 1024) {
        host->deletion = {};
        host->sent_message.forget();
        return;
    }
    host->sent_message.observe(id, before, after, own_deletion);
    host->deletion.observe(std::move(id), std::move(before), std::move(after));
}

std::string_view vime::document_before(const vime_host *host) {
    if (!host || host->private_input || host->composing()) return {};
    return host->deletion.before;
}

std::string_view vime::ranking_context(const vime_host *host) {
    if (!host || host->private_input) return {};
    if (!host->left_context.empty()) return host->left_context;
    return host->sent_message.generation_context();
}

uint32_t vime::ranking_language(const vime_host *host) {
    if (!host || host->tail.active() || host->private_input || host->expanded || host->grid_count ||
        host->highlighted || !host->composing()) return 0;
    std::string raw_u;
    if (host->is_radical_lookup(raw_u)) return 0;
    const auto layout = host->layout;
    if (layout == VIME_ROMAJI || layout == VIME_JA) return VIME_JA;
    if (layout == VIME_ZH || layout == VIME_NINE_KEY || layout == VIME_SHUANGPIN || layout == VIME_BOPOMOFO)
        return VIME_ZH;
    return 0;
}

void vime::set_special_options(vime_host *host, std::string date_format, std::string time_format,
                               bool has_offset, int offset_seconds) {
    if (!host) return;
    auto &options = host->special_options;
    bool changed = options.has_offset != has_offset || (has_offset && options.offset_seconds != offset_seconds);
    if (date_format == "chinese" || date_format == "hyphen" || date_format == "slash") {
        changed |= options.date_format != date_format;
        options.date_format = std::move(date_format);
    }
    if (time_format == "colon" || time_format == "chinese") {
        changed |= options.time_format != time_format;
        options.time_format = std::move(time_format);
    }
    options.has_offset = has_offset;
    options.offset_seconds = has_offset ? offset_seconds : 0;
    if (!changed) return;
    if (host->composing() && !host->tail.active()) {
        refresh_candidates(host->session.get());
        host->grid_count = 0;
        host->highlighted.reset();
    }
    host->sync_date(host->session.get(), host->layout);
}

void vime::document_clusters(vime_host *host, std::vector<std::string> clusters) {
    if (!host) return;
    std::string joined;
    for (auto &c : clusters) joined += c;
    if (joined != document_before(host)) throw vime_status(VIME_INVALID_INPUT);
    host->deletion.clusters = std::move(clusters);
}

vime::Management vime::management(vime_host *host) {
    if (!host || (host->private_input && host->in_field) || host->store_path.empty())
        throw vime_status(VIME_UNSUPPORTED);
    return {host->dict.get(), host->store_path};
}

void vime::reload_management(vime_host *host) {
    if (!host->store || host->private_input) return;
    if (host->store->data->open() != VIME_OK) throw vime_status(VIME_CORRUPT_STORE);
    vime_session_set_store(host->session.get(), host->store.get());
}

std::string vime::learned_words(vime_host *host, const LearnedRequest &request,
                                bool ja_ready, bool zh_ready) {
    Personal snapshot(management(host).path);
    if (snapshot.open() != VIME_OK) throw vime_status(VIME_CORRUPT_STORE);
    const ExclusionList *exclusions = (host->preferences & VIME_PREF_REGION_CN)
        ? &host->learning_exclusions : nullptr;
    auto reply = request.run(snapshot, host->dict.get(), ja_ready, zh_ready, exclusions);
    if (request.operation == "clear" && request.language == "all") {
        host->calibration = {};
        host->calibration_loaded = false;
        if (unlink(host->calibration_path().c_str()) && errno != ENOENT) throw vime_status(VIME_IO_ERROR);
    }
    if (request.operation == "clear" || request.operation == "forget") {
        if (request.language == "all" || request.language == "zh") {
            if (request.operation == "clear") {
                host->negative_evidence.clear();
            } else if (!request.text.empty()) {
                std::erase_if(host->negative_evidence, [&](const auto &kv) {
                    const auto tab = kv.first.find('\t');
                    return tab != std::string::npos &&
                           std::string_view(kv.first).substr(tab + 1) == request.text;
                });
            }
        }
        host->clear_post_commit_state();
        host->live_surfaces.clear();
        host->sent_message.forget();
    }
    if (!host->private_input && host->store && request.operation != "summary" && request.operation != "list" &&
        request.operation != "export") {
        *host->store->data = std::move(snapshot);
        vime_session_set_store(host->session.get(), host->store.get());
    }
    return reply;
}

std::string vime::import_scel(vime_host *host, Personal &store, std::string_view bytes) {
    const ExclusionList *exclusions = (host->preferences & VIME_PREF_REGION_CN)
        ? &host->learning_exclusions : nullptr;
    return CellDictionary{bytes}.merge(store, host->dict.get(), exclusions);
}

std::string vime::resolve_tap(vime_host *host, double x, double y, unsigned bucket, char32_t touched,
                              std::span<const KeyBody> keys, bool prior, std::string_view held, int interval) {
    if (!host || host->private_input) return "{}";
    auto raw = std::find_if(keys.begin(), keys.end(), [&](auto &key) { return key.letter == touched; });
    if (raw == keys.end()) return "{}";
    host->prepare_calibration();
    if (host->active() == 2) {
        bucket |= 16;
        if (host->layout == VIME_CHEONJIIN) bucket |= 8;
    }
    auto hit = host->calibration.resolve(x, y, bucket, *raw, keys, interval, [&](char32_t key) {
        return !prior || (bucket & 8) || plausible_key(host->session.get(), held, key);
    });
    auto &key = hit.body;
    return "{\"letter\":" + quote(encode({&key.letter, 1})) + ",\"raw\":" + quote(encode({&touched, 1}))
         + ",\"calibrated\":" + (hit.calibrated ? "true" : "false")
         + ",\"corrected\":" + (hit.corrected ? "true" : "false")
         + ",\"body\":[" + std::to_string(key.x) + "," + std::to_string(key.y) + ","
         + std::to_string(key.w) + "," + std::to_string(key.h) + "]}";
}

void vime::record_tap(vime_host *host, Touch tap) {
    if (!host || host->private_input) return;
    host->prepare_calibration();
    if (host->active() == 2) {
        tap.bucket |= 16;
        if (host->layout == VIME_CHEONJIIN) tap.bucket |= 8;
    }
    host->calibration.record(tap);
}

std::string vime::catalogs(const vime_host *host) {
    if (!host) return "{}";
    namespace data = catalog_data;
    constexpr std::string_view common[]{data::chinese, data::japanese, data::korean, data::english};
    // Join the language-specific first page to the shared list without
    // parsing a JSON document on the keyboard thread.
    std::string output = "{\"symbols\":[";
    output += common[host->ui_language()];
    output += ',';
    output += data::symbols.substr(1);
    output += ",\"kaomoji\":";
    output += data::kaomoji;
    output += ",\"symbolVariants\":";
    output += data::symbolVariants;
    output += ",\"emoji\":";
    output += data::emoji.substr(0, data::emoji.size() - 1);
    output += ',';
    output += host->preferences & VIME_PREF_REGION_CN ? data::flags_cn : data::flags;
    output += "],\"tones\":";
    output += data::tones;
    return output + "}";
}

std::string vime::key_info(vime_host *host, const SwipeMap &custom, bool address) {
    if (!host) return "{}";
    return "{" + host->labels.fields(host->ui_language(), host->english_overlay ? uint32_t(VIME_ENGLISH) : host->layout,
                                    host->preferences, host->dict.get(), custom, address) + "}";
}

std::string vime::lookup_reading(const vime_host *host, bool japanese, std::string_view text) {
    if (!host || host->private_input || host->composing()) return {};
    vime_session *raw = nullptr;
    if (host->active() != int(japanese) &&
        vime_session_create(host->dict.get(), japanese ? VIME_JA : VIME_ZH, &raw) != VIME_OK) return {};
    Session lookup(raw, vime_session_destroy);
    auto [surface, reading] = selection_reading(raw ? raw : host->session.get(), text);
    if (reading.empty() || japanese) return reading;
    std::erase(reading, ' ');
    return surface + "\n" + reading;
}

std::string vime::glide_words(const vime_host *host, std::span<const vime_point> trace, const vime_point *keys) {
    std::string words;
    vime_session *tmp = nullptr;
    if (host && vime_session_create(host->dict.get(), VIME_ENGLISH, &tmp) == VIME_OK) {
        Session lookup(tmp, vime_session_destroy);
        if (vime_glide(tmp, trace.data(), trace.size(), keys) == VIME_OK) {
            auto n = std::min(5u, vime_candidate_count(tmp));
            for (uint32_t i = 0; i < n; ++i) {
                vime_candidate c{};
                if (vime_candidate_at(tmp, i, &c) == VIME_OK) add(words, quote(c.text));
            }
        }
    }
    return "{\"words\":[" + words + "]}";
}

vime_host *vime_host_open(const char *path) {
    return vime_host_open_cached(path, nullptr);
}

vime_host *vime_host_open_cached(const char *path, const char *cache) {
    return vime_host_open_with_store(path, cache, nullptr);
}

vime_host *vime_host_open_with_store(const char *path, const char *cache, const char *store_path) {
    try {
        auto host = std::make_unique<vime_host>();
        vime_dictionary *dictionary = nullptr;
        if (vime_dictionary_map_cached(path, cache, &dictionary) != VIME_OK) return nullptr;
        host->dict.reset(dictionary);
        if (path) host->load_resources(path);
        if (store_path) {
            host->store_path = store_path;
            if (*store_path) host->next_words.open(std::string(store_path) + ".next");
        }
        Edits edits;
        return host->change(0, 0, false, edits) == VIME_OK ? host.release() : nullptr;
    } catch (...) { return nullptr; }
}

void vime_host_close(vime_host *host) { delete host; }

const char *vime_host_send(vime_host *host, const char *command, int32_t value,
                           int32_t extra, const char *text, uint64_t revision) {
    if (!host || !command) return nullptr;
    try {
        Edits edits;
        auto status = host->act(command, value, extra, text ? text : "", revision, edits);
        if (!host->private_input && status == VIME_OK) {
            if (std::string_view(command) == "backspace") host->calibration.backspace();
            else if (edits.boundary) host->calibration.commit();
            if (std::string_view(command) == "setMode" || std::string_view(command) == "toggleEnglish")
                host->calibration.clear();
        }
        return host->state(edits, status, std::string_view(command) == "expandedCandidates"
                           ? uint32_t(std::clamp(value, 1, 512)) : 0);
    } catch (...) { return nullptr; }
}
