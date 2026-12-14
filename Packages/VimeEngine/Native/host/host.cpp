#include <vime/host.h>
#include "dictionary.hpp"
#include "rank.hpp"
#include "caret.hpp"
#include "chinese.hpp"
#include "kana.hpp"
#include "keyboard.hpp"
#include "deletion.hpp"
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
#include <charconv>
#include <optional>
#include <unordered_map>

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
    Session session{nullptr, vime_session_destroy};
    int language = 0, chinese = 0, korean = 0;
    uint32_t layout = VIME_ZH;
    bool traditional = false, live = false, private_input = true;
    int preferences = VIME_PREF_TRADITIONAL_LAYOUTS;
    bool explicit_script = false;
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
        if (!(preferences & script_bit(code))) return explicit_script ? VIME_SIMPLIFIED : VIME_ORIGINAL;
        if (code == 7) return VIME_HONG_KONG;
        return preferences & VIME_PREF_TAIWAN ? VIME_TAIWAN : VIME_TRADITIONAL;
    }

    uint32_t options(uint32_t target) const {
        uint32_t flags = 0;
        if (target == VIME_KOREAN && (preferences & VIME_PREF_KOREAN_ONLY))
            flags |= VIME_KOREAN_ONLY;
        if (target == VIME_ROMAJI) {
            if (preferences & VIME_PREF_PINYIN_KANJI) flags |= VIME_PINYIN_KANJI;
            if (preferences & VIME_PREF_KATAKANA) flags |= VIME_MIXED_ENGLISH;
        } else if (chinese_layout(target)) {
            flags |= VIME_HOLD_PREFIX;
            if (target == VIME_NINE_KEY || target == VIME_SHUANGPIN || target == VIME_JYUTPING)
                flags |= VIME_DISPLAY_READING;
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
        // A preference change can move a displayed index without any keystroke.
        constexpr int overlays = VIME_PREF_NO_RADICAL | VIME_PREF_KATAKANA | VIME_PREF_REGION_CN;
        if (((preferences ^ bits) & overlays) && !tail.active() && composing()) {
            refresh_candidates(session.get());
            grid_count = 0;
            highlighted.reset();
        }
        preferences = bits;
        if (!(bits & VIME_PREF_SUGGESTIONS)) {
            next_suggestions.clear();
            chinese_tail.clear();
        }
        explicit_script = true;
        live = bits & VIME_PREF_LIVE;
        if (tail.active() && traditional != bool(bits & script_bit(chinese))) {
            tail.revision = refresh_candidates(session.get());
            grid_count = 0;
        }
        traditional = bits & script_bit(chinese);
        if (active() == 0) return vime_set_script(session.get(), script(chinese));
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
    uint64_t suggestion_revision = 0;
    struct LeadingColumn {
        std::string base_input, anchor, picked, applied_input;
        std::vector<std::string> exact, corrections;
        void clear() { *this = {}; }
    } leading;
    bool calibration_loaded = false;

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

    bool prediction_blocked(std::string_view text) const {
        if (text.empty()) return false;
        switch (active()) {
            case 0: return prediction_blocklist_zh.matches(text);
            case 1: return prediction_blocklist_ja.matches(text);
            case 2: return prediction_blocklist_ko.matches(text);
            default: return false;
        }
    }

    bool suggestion_blocked(std::string_view candidate, std::string_view tail_ctx) const {
        if (candidate.empty() || hidden(candidate)) return true;
        if (prediction_blocked(candidate)) return true;
        if (!tail_ctx.empty()) {
            std::string joined(tail_ctx);
            joined += candidate;
            if (prediction_blocked(joined) && !prediction_blocked(tail_ctx)) return true;
        }
        return false;
    }

    // Up to eight scalars, even if the editor sent a whole document.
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

    void refine_chinese_suggestions(std::string_view anchor) {
        // Match only complete anchors, within the last uninterrupted run of Han characters.
        if (chinese_tail.size() <= anchor.size()) return;
        std::u32string chars;
        if (!decode(chinese_tail, chars)) return;
        const auto start = std::find_if_not(chars.rbegin(), chars.rend(), ideograph).base();
        std::u32string_view suffix(start, chars.end());
        std::vector<std::string> matches;
        auto collect = [](void *raw, const char *word, const char *, uint32_t cost) {
            // language_pack.py uses 1000 * log(10^8) for a frequency of one or unknown.
            if (cost < 18421) static_cast<std::vector<std::string> *>(raw)->emplace_back(word);
        };
        while (!suffix.empty()) {
            const auto prefix = encode(suffix);
            if (prefix.size() <= anchor.size()) return;
            vime_lookup(dict.get(), VIME_ZH, prefix.c_str(), 1, 8, collect, &matches);
            if (!matches.empty()) break;
            suffix.remove_prefix(1);
        }
        // Promote just one agreement between the longest matching phrase and the
        // last word. For 我 + 想 this favors 要 over the phrase-only continuation 我.
        auto &out = next_suggestions;
        for (const auto &word : matches) {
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
        suggestion_revision = 0;
        if (private_input || !(preferences & VIME_PREF_SUGGESTIONS) || composing() || anchor.empty()) return;
        std::string combined = active() == 0 ? chinese_tail : context_tail(left_context);
        combined += anchor;
        const auto tail_ctx = context_tail(combined);
        struct Collect {
            const vime_host *host;
            std::string_view tail_ctx;
            std::vector<std::string> &out;
        } ctx{this, tail_ctx, next_suggestions};
        auto accept = [](void *raw, const char *word, const char *, uint32_t) {
            auto &c = *static_cast<Collect *>(raw);
            if (!word || !*word || c.out.size() >= 8) return;
            std::string_view sv(word);
            if (c.host->suggestion_blocked(sv, c.tail_ctx)) return;
            if (std::find(c.out.begin(), c.out.end(), sv) == c.out.end()) c.out.emplace_back(sv);
        };
        std::string key(anchor);
        if (active() == 1) {
            vime_japanese_next(dict.get(), key.c_str(), 16, accept, &ctx);
        } else if (active() == 0) {
            vime_lookup(dict.get(), VIME_ZH, key.c_str(), 1, 16, accept, &ctx);
            chinese_tail = tail_ctx;
            refine_chinese_suggestions(anchor);
        }
        if (active() == 2) {
            korean_next.visit(anchor, [&](const std::string &word) { accept(&ctx, word.c_str(), "", 0); });
        }
        if (!next_suggestions.empty()) suggestion_revision = new_candidate_revision();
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
        if (active() != 0 || layout != VIME_ZH || tail.active() || !composing()) return {};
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
        if (layout != VIME_ZH || !composing() || tail.active() || !caret_at_end(s)) return false;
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
        auto natural = pinyin::first_preedit_syllable(std::string_view(vime_preedit(s)).substr(chosen.size()));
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
    };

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
            return special::japanese_candidates(vime_preedit(s), opt);
        return {};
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
                for (auto &hanzi : radical_table.lookup(std::string_view(raw_u).substr(1), std::min<size_t>(32, max_items))) {
                    auto [_, rd] = selection_reading(s, hanzi);
                    items.push_back({true, 0, std::move(hanzi), rd, 0, VIME_LITERAL, "", std::move(rd), ""});
                }
            }
            std::string literal;
            for (char ch : raw_u) if (ch != '\'') literal.push_back(ch);
            if (!literal.empty() && items.size() < max_items)
                items.push_back({true, 0, std::move(literal), "", 0, VIME_LITERAL, "", "", ""});
            if (items.size() > max_items) items.resize(max_items);
            return items;
        }
        const uint32_t native_total = vime_candidate_count(s);
        const auto tm = special::current_tm(special_options);
        const bool is_ja = active() == 1;
        const bool use_hints = is_ja && (preferences & VIME_PREF_KATAKANA) && !katakana_english.empty();
        items.reserve(std::min<uint32_t>(native_total, max_items) + 8);
        for (uint32_t index = 0; index < native_total && items.size() < max_items + 8; ++index) {
            vime_candidate c{};
            if (vime_candidate_at(s, index, &c) != VIME_OK) break;
            revision = c.revision;
            auto flags = vime_candidate_flags(s, revision, index);
            if ((flags & (VIME_COMPLETION | VIME_SPELLING | VIME_PARTICLE)) && prediction_blocked(c.text))
                continue;
            std::string text(c.text);
            if ((flags & (VIME_REGISTERED | VIME_SHORTCUT)) && phrase_template::contains_variable(text))
                text = phrase_template::expand(text, tm, is_ja);
            std::string hint, note, ruby;
            if (use_hints) {
                auto h = katakana_english.hint(text);
                if (!h.empty()) { hint.assign(h); note.assign(h); }
            }
            if ((flags & VIME_PINYIN_KANJI) && c.reading && *c.reading) ruby.assign(c.reading);
            const PinyinFalseFriendsTable::Entry *ff = (is_ja && (flags & VIME_PINYIN_KANJI) && !false_friends.empty())
                ? false_friends.find(text) : nullptr;
            if (ff) note = ff->meaning;
            items.push_back({false, index, std::move(text), c.reading, c.consumed, flags,
                             std::move(hint), std::move(note), std::move(ruby)});
            if (ff && !ff->equivalent_surface.empty()) {
                bool dup = std::any_of(items.begin(), items.end(),
                                       [&](const DisplayItem &i) { return i.text == ff->equivalent_surface; });
                if (!dup) {
                    items.push_back({true, 0, ff->equivalent_surface, ff->equivalent_reading, 0,
                                     VIME_PINYIN_KANJI, "", "日文对应", ff->equivalent_reading});
                }
            }
        }

        auto has_text = [&](std::string_view value) {
            return std::any_of(items.begin(), items.end(), [&](const DisplayItem &item) { return item.text == value; });
        };

        // Japanese KatakanaEnglish loanword overlay (e.g. taxi -> タクシー).
        if (layout == VIME_ROMAJI && (preferences & VIME_PREF_KATAKANA) && !katakana_english.empty() && composing()) {
            const auto raw = japanese_raw_keys(s);
            const auto kata = katakana_english.first_katakana(raw);
            if (!kata.empty() && !has_text(kata)) {
                const bool romaji = KatakanaEnglishTable::is_plausible_romaji(vime_preedit(s));
                if (!romaji || raw.size() >= 4) {
                    const size_t pos = romaji ? std::min<size_t>(3, items.size()) : 0;
                    std::string hint(katakana_english.hint(kata));
                    items.insert(items.begin() + pos,
                                 DisplayItem{true, 0, std::string(kata), std::string(kata), 0, VIME_LITERAL,
                                             hint, hint, ""});
                }
            }
        }

        // Date/time/era special conversions.
        auto specials = special_candidates();
        if (!specials.empty()) {
            size_t pos = std::min<size_t>(1, items.size());
            for (const auto &value : specials) {
                if (has_text(value)) continue;
                items.insert(items.begin() + pos++, DisplayItem{true, 0, value, "", 0, VIME_CALENDAR, ""});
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
            for (size_t i = 0; i < emoji_list.size(); ++i) {
                // One exact lead emoji may follow three words. Keep eight words before the rest.
                const size_t pos = std::min(items.size(), i == 0 && promote_first ? 3u : 8 + i);
                // In the skin tone last chosen for it.
                if (auto toned = emoji_tones.find(emoji_list[i]); toned != emoji_tones.end()) emoji_list[i] = toned->second;
                items.insert(items.begin() + pos, DisplayItem{true, 0, std::move(emoji_list[i]), "", 0, VIME_LITERAL, ""});
            }
        }

        // The system lexicon: replacements lead, as the user's own phrases
        // do; contact names come after the first two words.
        if (!system_lexicon.empty() && composing()) {
            const std::vector<std::string> *lead = nullptr, *names = nullptr;
            std::string key;
            if (is_ja) {
                std::u32string kana;
                decode(vime_preedit(s), kana);
                if (!kana.empty() && std::none_of(kana.begin(), kana.end(), [](char32_t c) { return c < 0x80; })) {
                    key = katakana_of(vime_preedit(s));
                    if (auto found = system_lexicon.shortcuts.find(key); found != system_lexicon.shortcuts.end())
                        lead = &found->second;
                }
            } else if (key = open_letters(s); !key.empty()) {
                if (auto found = system_lexicon.replacements.find(key); found != system_lexicon.replacements.end())
                    lead = &found->second;
                if (auto found = system_lexicon.contacts.find(key); found != system_lexicon.contacts.end())
                    names = &found->second;
            }
            size_t pos = 0;
            if (lead) for (const auto &text : *lead) {
                if (has_text(text)) continue;
                items.insert(items.begin() + pos++, DisplayItem{true, 0, text, "", 0, VIME_SHORTCUT, ""});
            }
            if (names) {
                pos = std::min(items.size(), pos + 2);
                for (const auto &name : *names) {
                    if (has_text(name)) continue;
                    items.insert(items.begin() + pos++, DisplayItem{true, 0, name, "", 0, VIME_REGISTERED, ""});
                }
            }
        }

        // Katakana mode leads with the whole input in katakana.
        if (is_ja && katakana_mode && !items.empty()) {
            uint32_t whole = 0;
            for (const auto &item : items) whole = std::max(whole, item.consumed);
            auto found = std::find_if(items.begin(), items.end(), [&](const DisplayItem &item) {
                return !item.overlay && item.consumed == whole && !item.reading.empty() &&
                       item.text == katakana_of(item.reading) &&
                       std::none_of(item.text.begin(), item.text.end(), [](unsigned char c) { return c < 0x80; });
            });
            if (found != items.end()) std::rotate(items.begin(), found, found + 1);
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
    std::string inserted, decoder_commit, original_selection, last_reading;
    // A reconverted selection not yet edited, which keeps its own text first.
    bool reconverted = false;
    std::pair<std::string, std::string> selection_fallback;
    bool commit_matches = false;
    /// Japanese types katakana: the preedit, the first candidate and Return.
    bool katakana_mode = false;
    bool composing() const { return *vime_preedit(session.get()); }
    int active() const { return layout == VIME_ENGLISH ? 3 : language; }

    void reset() {
        vime_reset(session.get());
        clear_host_state();
    }

    void clear_host_state() {
        tail = {};
        leading.clear();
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
        last_reading.clear();
        original_selection.clear();
        reconverted = false;
        inserted.clear();
        decoder_commit.clear();
    }

    vime_status privacy(bool enabled) {
        if (private_input == enabled) return VIME_OK;
        calibration.clear();
        if (enabled) {
            sent_message.forget();
            left_context.clear();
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
            receipt = 0;
            learning_suppressed = false;
            commit_matches = false;
            last_reading.clear();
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
            edits.insert((active() == 0 ? chinese_chosen(s) : std::string{}) + picked.text);
            reset();
            return VIME_OK;
        }
        vime_candidate c{};
        auto status = vime_candidate_at(s, picked.native_index, &c);
        if (status != VIME_OK) return revision ? VIME_STALE : status;
        std::string previous = active() == 1 && !private_input ? vime_preedit(s) : "";
        const char *text = nullptr;
        status = vime_select(s, revision ? revision : c.revision, picked.native_index, &text);
        if (status != VIME_OK) return status;
        original_selection.clear();
        reconverted = false;
        commit_matches = false;
        last_reading = composing() ? "" : std::move(previous);
        receipt = c.revision;
        // A registered word or shortcut shows its expanded text; the words
        // chosen ahead of it stay in front (我 then 早安呀 for zaoan).
        std::string committed(text);
        if ((picked.flags & (VIME_REGISTERED | VIME_SHORTCUT)) && !committed.empty()) {
            const std::string_view word(c.text);
            committed = (std::string_view(committed).ends_with(word)
                ? committed.substr(0, committed.size() - word.size()) : std::string{}) + picked.text;
        }
        learning_suppressed = (preferences & VIME_PREF_REGION_CN) && learning_exclusions.matches(committed);
        // Undo checks what the editor actually received, while the decoder
        // retains its original template or word without host-added spacing.
        decoder_commit = text;
        inserted = active() == 2 && word_boundary ? committed + " " : committed;
        if (active() == 3) edits.direct(s);
        else edits.insert(inserted);
        highlighted.reset();
        const bool suggest = active() != 2 || (word_boundary && !(picked.flags & VIME_MIXED_ENGLISH));
        if (suggest && !composing() && !committed.empty()) refresh_suggestions(committed);
        else next_suggestions.clear();
        return VIME_OK;
    }

    // Space and Return preserve what was composed even if a learned
    // completion is ranked above the literal. Only a row tap accepts it.
    vime_status commit_korean(Edits &edits, bool space) {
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

    // Without live conversion, Return commits the kana as typed unless a
    // candidate or a conversion range was chosen first. Once part of the
    // input was converted, Return converts the rest too.
    std::optional<uint32_t> kana_choice(const vime_session *s) const {
        // A reconverted selection keeps its own text first.
        if (active() != 1 || live || highlighted || reconverted || !kana_range(s).ends_with("｜"))
            return std::nullopt;
        uint64_t version = 0;
        const auto items = build_display(60, version);
        uint32_t whole = 0;
        for (const auto &item : items) whole = std::max(whole, item.consumed);
        // The kana itself, which the dictionary may list as a word too.
        for (uint32_t i = 0; i < items.size(); ++i) {
            const auto &item = items[i];
            if (!item.overlay && item.consumed == whole && item.text == typed_kana(item.reading) &&
                std::none_of(item.text.begin(), item.text.end(), [](unsigned char c) { return c < 0x80; }))
                return i;
        }
        return std::nullopt;
    }

    void confirm(Edits &edits, bool as_typed = true) {
        auto *s = session.get();
        if (tail.active()) {
            edits.insert(tail.literal(s));
            reset();
            return;
        }
        if (active() == 3) { reset(); return; }
        if (active() == 2 && composing()) { commit_korean(edits, false); return; }
        if (active() == 0) vime_set_caret(s, UINT32_MAX);
        if (active() == 1 && highlighted) select(*highlighted, 0, edits);
        else if (auto kana = as_typed ? kana_choice(s) : std::nullopt) select(*kana, 0, edits);
        vime_set_range(s, 0);
        while (composing()) {
            // Prefix selections shorten the raw input or commit it.
            if (!vime_candidate_count(s) || select(highlighted.value_or(0), 0, edits) != VIME_OK) {
                edits.insert(active() == 1 ? typed_kana(vime_preedit(s)) : std::string(vime_preedit(s)));
                break;
            }
        }
        reset();
    }

    vime_status change(int target, int code, bool english, Edits &edits) {
        if (target < 0 || target > 2 || code < 0 || code >= int(std::size(layouts)))
            return VIME_INVALID_ARGUMENT;
        uint32_t next = target == 0 ? layouts[code] : target == 1 ? uint32_t(VIME_ROMAJI) :
                        code == 1 ? uint32_t(VIME_CHEONJIIN) : uint32_t(VIME_KOREAN);
        if (english) next = VIME_ENGLISH;
        if (session && next == layout) return receipt ? VIME_OK : apply_scheme();
        vime_session *raw = nullptr;
        auto status = vime_session_create(dict.get(), next, &raw);
        if (status != VIME_OK) return status;
        Session fresh(raw, vime_session_destroy);
        if (next == VIME_SHUANGPIN && !labels.scheme.empty()) {
            status = vime_set_shuangpin(raw, labels.scheme.c_str());
            if (status != VIME_OK) return status;
        }
        if (!private_input) vime_session_set_store(raw, store.get());
        auto flags = options(next);
        if (flags && (status = vime_set_options(raw, flags)) != VIME_OK) return status;
        if (target == 0 && !english) {
            if ((status = vime_set_script(raw, script(code))) != VIME_OK) return status;
            traditional = preferences & script_bit(code);
            chinese = code;
        }
        if (target == 2 && !english) korean = code;
        sync_date(raw, next);
        if (session) confirm(edits);
        session = std::move(fresh);
        language = target;
        layout = next;
        if (layout == VIME_SHUANGPIN) applied_scheme = labels.scheme;
        applied_options = flags;
        return VIME_OK;
    }

    vime_status type(std::string_view text, Edits &edits) {
        auto *s = session.get();
        if (active() == 0 && layout != VIME_NINE_KEY && !text.empty()) {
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
        if (!private_input) vime_session_set_store(tmp, store.get());
        if ((status = vime_set_options(tmp, applied_options)) != VIME_OK) return status;
        sync_date(tmp, layout);
        status = vime_type(tmp, new_text.c_str(), new_text.size());
        if (status != VIME_OK) return status;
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
        shown.back() = next[0];
        return retype(shown);
    }

    vime_status kana(std::string_view command, int key, int flick, Edits &edits) {
        if (active() != 1 || key < 0 || key >= 10 || flick < 0 || flick > 4) return VIME_INVALID_ARGUMENT;
        auto *s = session.get();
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
        if (!is_key(VIME_JA, next)) {
            confirm(edits);
            edits.insert(text);
            return VIME_OK;
        }
        if (replace) {
            shown.back() = next;
            auto status = retype(shown);
            if (status != VIME_OK) return status;
        } else {
            auto status = type(text, edits);
            if (status != VIME_OK) return status;
        }
        if (command == "kana" && flick == 0) { pad.last = key; pad.time = now; }
        if (command == "kanaUndo" && open >= 0) { pad.last = open; pad.time = now; }
        return VIME_OK;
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
        if (items[index].overlay) {
            if (commit || cmd == "forgetCandidate") return VIME_UNSUPPORTED;
            edits.fields = ",\"characters\":[]";
            return VIME_OK;
        }
        index = items[index].native_index;
        if (vime_candidate_at(s, index, &c) != VIME_OK ||
            (revision && c.revision != revision)) return VIME_STALE;
        if (cmd == "forgetCandidate") {
            auto status = forget_word(s, c.revision, index);
            if (status == VIME_OK) highlighted.reset();
            return status;
        }
        std::u32string keys, chars;
        if (active() != 0 || c.consumed != chinese_open_keys(s) ||
            !decode(c.text, chars) || chars.size() < 2 || chars.size() > 8 ||
            !std::all_of(chars.begin(), chars.end(), ideograph)) chars.clear();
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
        edits.insert(chinese_chosen(s) + encode(std::u32string_view(chars).substr(offset, 1)));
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
            struct Matches { const vime_host *host; std::string &items; } context{this, matches};
            auto status = vime_emoji_search(dict.get(), query.c_str(), 64,
                [](void *out, const char *emoji, const char *, uint32_t) {
                    auto &m = *static_cast<Matches *>(out);
                    if (!m.host->hidden(emoji)) add(m.items, quote(emoji));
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
            return vime_rank_finish(s, revision, costs, count);
        }
        if (cmd == "rankFreeze" || cmd == "expandedCandidates" || cmd == "candidateActions" ||
            cmd == "deleteStepsBegin" || cmd == "hostChanged" || (cmd == "setExpanded" && value)) {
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
            edits.fields = "," + labels.fields(active(), layout, preferences, dict.get(), {}, value != 0);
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
            if (private_input || !(preferences & VIME_PREF_SUGGESTIONS) || composing() || active() > 1)
                return VIME_UNSUPPORTED;
            if (revision && revision != suggestion_revision) return VIME_STALE;
            std::vector<std::string> words;
            const auto tail_ctx = context_tail(active() == 0 ? chinese_tail : context_tail(left_context));
            for (std::string_view rest = text; !rest.empty() && words.size() < 12;) {
                auto end = rest.find('\n');
                std::string word(rest.substr(0, end));
                rest = end == rest.npos ? std::string_view{} : rest.substr(end + 1);
                if (word.empty() || suggestion_blocked(word, tail_ctx) ||
                    std::find(words.begin(), words.end(), word) != words.end()) continue;
                words.push_back(std::move(word));
            }
            next_suggestions = std::move(words);
            suggestion_revision = next_suggestions.empty() ? 0 : new_candidate_revision();
            return VIME_OK;
        }
        if (cmd == "dismissSuggestions") {
            next_suggestions.clear();
            suggestion_revision = 0;
            if (active() == 3) reset();
            return VIME_OK;
        }
        if (cmd == "selectionFallback") {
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
                for (char c : fallback.second) {
                    if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
                    if (c >= 'a' && c <= 'z') spelled += c;
                    else if (c == ' ' && !spelled.empty() && spelled.back() != '\'') spelled += '\'';
                    else if (c != ' ') { spelled.clear(); break; }
                }
                while (!spelled.empty() && spelled.back() == '\'') spelled.pop_back();
                if (!spelled.empty()) {
                    reading = fallback.second;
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
            return select(uint32_t(value), grid_revision, edits, true);
        }
        if (cmd == "candidateActions" || cmd == "chooseCharacter" || cmd == "forgetCandidate")
            return menu(cmd, uint32_t(value), text, revision, edits);
        if (cmd == "emojiSearch") return search(text, edits);
        if (cmd == "englishWord" || cmd == "contraction") {
            if (cmd == "englishWord") {
                auto hints = word_hints(s, text);
                std::string words, symbols;
                for (auto &word : hints.completions) add(words, quote(word));
                for (auto &symbol : hints.emoji) if (!hidden(symbol)) add(symbols, quote(symbol));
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
            if (!commit_matches) last_reading.clear();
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
            }
            calibration.clear();
            if (cmd == "startInput" && !private_input) {
                auto status = privacy(true);
                if (status != VIME_OK) return status;
            } else reset();
            sync_date(session.get(), layout);
            return apply_scheme();
        }
        if (cmd == "setMode") return change(value, extra, false, edits);
        if (cmd == "toggleEnglish") return change(language, language == 2 ? korean : language ? 0 : chinese, active() != 3, edits);
        if (cmd == "select") return select(uint32_t(value), revision, edits, true);
        if (cmd == "backspace" && (preferences & VIME_PREF_UNDO_CONVERSION) &&
            active() == 1 && commit_matches && receipt && !composing()) cmd = "reconvertCommit";
        if (cmd == "reconvertCommit") {
            if (!commit_matches || active() != 1 || !receipt || composing()) return VIME_STALE;
            revision = receipt;
            text = inserted.c_str();
        }
        if (cmd == "restore" || cmd == "reconvertCommit") {
            if (!receipt || revision != receipt || inserted != text) return VIME_STALE;
            auto status = vime_restore(s, revision, decoder_commit.c_str());
            if (status != VIME_OK) return status;
            if (active() == 3) edits.direct(s);
            else {
                std::u32string chars;
                decode(inserted, chars);
                edits.remove(chars.size());
            }
            receipt = 0;
            inserted.clear();
            chinese_tail.clear();
            decoder_commit.clear();
            last_reading.clear();
            commit_matches = false;
            next_suggestions.clear();
            suggestion_revision = 0;
            return VIME_OK;
        }
        if (cmd == "space" || cmd == "spaceAlternate") {
            if (!composing()) {
                reset();
                const bool wide = (active() == 1 && (preferences & VIME_PREF_WIDE_SPACE)) != (cmd == "spaceAlternate");
                edits.insert(wide ? "　" : " ");
                return VIME_OK;
            }
            if (active() == 2) return commit_korean(edits, true);
            if (tail.active()) return select(0, 0, edits);
            uint64_t display_rev = 0;
            auto n = uint32_t(build_display(60u, display_rev).size());
            if (active() == 1 && n) {
                vime_rank_freeze(s);
                // Live conversion already shows the first choice, except in
                // a narrowed range, where the first space takes it.
                highlighted = highlighted ? (*highlighted + 1) % n : live && n > 1 && !ranged(s) ? 1u : 0u;
                return VIME_OK;
            }
            if (n) return select(0, 0, edits);
            confirm(edits);
            return VIME_OK;
        }
        if (cmd == "enter") {
            if (active() == 2 && composing()) {
                auto status = commit_korean(edits, false);
                if (status != VIME_OK) return status;
                add(edits.items, "{\"return\":true}");
            } else if (!composing()) {
                reset();
                add(edits.items, "{\"return\":true}");
            } else if (active() == 0) {
                if (tail.active()) edits.insert(tail.literal(s));
                else if (layout == VIME_NINE_KEY) {
                    // As in the old session: the pinyin shown, not the digits
                    // (64426 returns nihao).
                    std::string shown = vime_preedit(s);
                    std::erase(shown, ' ');
                    std::erase(shown, '\'');
                    edits.insert(shown);
                } else edits.insert(chinese_literal(s));
                reset();
            } else if (active() == 1 && vime_candidate_count(s)) {
                const bool converted = highlighted.has_value();
                // A narrowed range commits only its part; the rest stays
                // marked (toukyou|hantenn returns 東京 and keeps はんてん).
                const bool narrowed = ranged(s);
                auto status = select(converted ? *highlighted : kana_choice(s).value_or(0), 0, edits);
                if (status != VIME_OK) return status;
                if (composing() && !narrowed) confirm(edits, !converted);
            } else confirm(edits);
            return VIME_OK;
        }
        if (cmd == "confirm" || cmd == "insertLiteral") {
            confirm(edits);
            if (cmd == "insertLiteral") edits.insert(text);
            return VIME_OK;
        }
        // Deleting during a conversion returns to the reading, as the old
        // session did; the next delete edits the kana.
        if (cmd == "backspace" && active() == 1 && highlighted && composing() && !tail.active()) {
            highlighted.reset();
            return VIME_OK;
        }
        highlighted.reset();
        if (cmd == "type" || cmd == "backspace" || cmd == "kana" || cmd == "kanaModifier" ||
            cmd == "replaceLastKana") {
            next_suggestions.clear();
            // The reconverted original stays until the input ends, as the
            // old keyboard kept its 原文 button while still composing.
            reconverted = false;
            last_reading.clear();
            commit_matches = false;
        }
        if (cmd == "type") return type(text, edits);
        if (cmd == "replaceLastKana") return replace_last_kana(text);
        if (cmd == "backspace") {
            if (tail.active()) {
                tail.keys.pop_back();
                tail.revision = refresh_candidates(s);
                grid_count = 0;
                return VIME_OK;
            }
            if (layout == VIME_ZH && !leading.applied_input.empty() && caret_at_end(s) &&
                leading.applied_input == vime_chinese_keys(s)) {
                const auto status = replace_pinyin(s, leading.base_input, {});
                if (status == VIME_OK) clear_host_state();
                return status;
            }
            auto status = vime_backspace(s);
            if (status == VIME_OUT_OF_RANGE && active() == 0 && composing()) return VIME_OK;
            if (status == VIME_OUT_OF_RANGE && !composing()) {
                chinese_tail.clear();
                edits.remove(1);
                return VIME_OK;
            }
            if (status == VIME_OK && active() == 3) edits.direct(s);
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
        std::string display = live ? vime_live_preedit(s) :
            active() == 1 && katakana_mode ? katakana_of(vime_preedit(s)) : std::string(vime_preedit(s));
        uint64_t revision = 0;
        if (!tail.active() && (composing() || active() == 3)) {
            auto items = build_display(max_items, revision);
            for (uint32_t idx = 0; idx < items.size(); ++idx) {
                const auto &entry = items[idx];
                std::string item = "{\"text\":" + quote(entry.text) + ",\"reading\":" + quote(entry.reading)
                    + ",\"consumed\":" + std::to_string(entry.consumed) + ",\"flags\":" + std::to_string(entry.flags);
                if (entry.flags & VIME_SPELLING) item += ",\"correction\":true";
                if (entry.flags & VIME_COMPLETION) item += ",\"suggestion\":true";
                if (!entry.hint.empty()) item += ",\"hint\":" + quote(entry.hint);
                else if ((entry.flags & VIME_SPELLING) && (preferences & VIME_PREF_SPELLING) && active() == 0)
                    item += ",\"hint\":" + quote(entry.reading);
                if (!entry.note.empty()) item += ",\"note\":" + quote(entry.note);
                if (!entry.ruby.empty()) item += ",\"ruby\":" + quote(entry.ruby);
                // Live conversion in a narrowed range shows its first
                // choice before the rest of the kana, as the old session did.
                const bool shown = highlighted ? *highlighted == idx : idx == 0 && live && active() == 1 && ranged(s);
                if (shown) {
                    display = entry.text + (entry.overlay ? "" : active() == 1 ? typed_kana(kana_suffix(s, entry.consumed))
                                                                                   : kana_suffix(s, entry.consumed));
                    if (highlighted) item += ",\"selected\":true";
                }
                add(choices, item + '}');
                ++n;
            }
        } else if (!tail.active() && !composing() && !next_suggestions.empty()) {
            revision = suggestion_revision;
            for (const auto &word : next_suggestions) {
                if (n >= max_items) break;
                add(choices, "{\"text\":" + quote(word) + ",\"reading\":\"\",\"consumed\":0,\"flags\":"
                    + std::to_string(VIME_COMPLETION) + ",\"suggestion\":true}");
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
                    + std::to_string(VIME_LITERAL) + "}");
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
                    if (locked && reading.starts_with(locked)) reading.remove_prefix(std::string_view(locked).size());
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
        response = "{\"status\":" + std::to_string(status) + ",\"edits\":[" + edits.items + "]"
            + ",\"language\":" + quote(names[active()]) + ",\"chineseLayout\":"
            + quote(chinese ? language_names[layouts[chinese]] : "fullPinyin")
            + ",\"traditional\":" + (traditional && active() == 0 ? "true" : "false")
            + ",\"comma\":" + quote(punctuation_mark(active(), preferences, false))
            + ",\"period\":" + quote(punctuation_mark(active(), preferences, true))
            + ",\"composing\":" + (composing() ? "true" : "false")
            + ",\"strip\":" + (n ? "true" : "false")
            + ",\"preedit\":" + quote(display)
            + ",\"caret\":" + std::to_string(caret)
            + ",\"revision\":" + std::to_string(revision)
            + ",\"candidates\":[" + choices + "],\"syllables\":[" + syllables + "]";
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
        if (active() == 1 || grid_limit) response += ",\"range\":" + quote(kana_range(s));
        if (!current_syllable.empty()) response += ",\"syllable\":" + quote(current_syllable);
        if (locked) response += ",\"lockedSyllables\":" + quote(locked);
        if (tail.accepts_dot()) response += ",\"compositionSymbols\":[\".\",\"。\"]";
        if (active() == 0) response += ",\"mode\":" + quote(traditional ? "繁" : "简");
        if (active() == 1) {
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
        if (composing()) response += ",\"space\":\"选词\",\"enter\":\"确认\"";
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
    vime_rank_batch batch{};
    auto status = vime_rank_begin(s, 8, budget_us, &batch);
    if (status != VIME_OK) return status;
    RankInput job;
    job.revision = batch.revision;
    job.language = language;
    if (job.language == VIME_JA) {
        job.reading = item.reading;
        std::erase(job.reading, ' ');
    }
    for (uint32_t i = 0; i < batch.count; ++i) {
        if (vime_candidate_at(s, i, &item) != VIME_OK || item.revision != batch.revision ||
            item.consumed != batch.consumed) return VIME_STALE;
        job.candidates.emplace_back(item.text);
    }
    out = std::move(job);
    return VIME_OK;
}

const char *vime::apply_rank(vime_host *host, uint64_t revision, std::span<const int32_t> costs) {
    if (!host || host->tail.active() || host->private_input || host->expanded || host->grid_count || host->highlighted ||
        costs.empty() || costs.size() > 8) return nullptr;
    if (vime_rank_finish(host->session.get(), revision, costs.data(), uint32_t(costs.size())) != VIME_OK)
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
    if (joined != document_before(host)) throw VIME_INVALID_INPUT;
    host->deletion.clusters = std::move(clusters);
}

vime::Management vime::management(vime_host *host) {
    if (!host || (host->private_input && host->in_field) || host->store_path.empty()) throw VIME_UNSUPPORTED;
    return {host->dict.get(), host->store_path};
}

void vime::reload_management(vime_host *host) {
    if (!host->store) return;
    if (host->store->data->open() != VIME_OK) throw VIME_CORRUPT_STORE;
    vime_session_set_store(host->session.get(), host->store.get());
}

std::string vime::learned_words(vime_host *host, const LearnedRequest &request,
                                bool ja_ready, bool zh_ready) {
    Personal snapshot(management(host).path);
    if (snapshot.open() != VIME_OK) throw VIME_CORRUPT_STORE;
    auto reply = request.run(snapshot, host->dict.get(), ja_ready, zh_ready);
    if (request.operation == "clear" && request.language == "all") {
        host->calibration = {};
        host->calibration_loaded = false;
        if (unlink(host->calibration_path().c_str()) && errno != ENOENT) throw VIME_IO_ERROR;
    }
    if (host->store && request.operation != "summary" && request.operation != "list" && request.operation != "export") {
        *host->store->data = std::move(snapshot);
        vime_session_set_store(host->session.get(), host->store.get());
    }
    return reply;
}

std::string vime::resolve_tap(vime_host *host, double x, double y, unsigned bucket, char32_t touched,
                              std::span<const KeyBody> keys, bool prior, std::string_view held, int interval) {
    if (!host || host->private_input) return "{}";
    auto raw = std::find_if(keys.begin(), keys.end(), [&](auto &key) { return key.letter == touched; });
    if (raw == keys.end()) return "{}";
    host->prepare_calibration();
    if (host->active() == 2) bucket |= 16;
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
    if (host->active() == 2) tap.bucket |= 16;
    host->calibration.record(tap);
}

std::string vime::catalogs(const vime_host *host) {
    if (!host) return "{}";
    namespace data = catalog_data;
    constexpr std::string_view common[]{data::chinese, data::japanese, data::korean, data::english};
    // Join the language-specific first page to the shared list without
    // parsing a JSON document on the keyboard thread.
    std::string output = "{\"symbols\":[";
    output += common[host->active()];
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
    return "{" + host->labels.fields(host->active(), host->layout, host->preferences,
                                    host->dict.get(), custom, address) + "}";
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
        if (store_path) host->store_path = store_path;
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
