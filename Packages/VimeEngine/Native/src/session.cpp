#include "chinese.hpp"
#include "caret.hpp"
#include "presentation.hpp"
#include "japanese.hpp"
#include "korean.hpp"
#include "english.hpp"
#include "personal.hpp"
#include "mandarin.hpp"
#include <optional>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <memory>
#include <tuple>

namespace {
using namespace vime;
constexpr size_t beam = 8;
std::atomic<uint64_t> next_revision{1};

struct Path {
    uint32_t cost;
    std::string text;
    std::string reading;
    uint32_t flags = 0;
    uint32_t right = 0;
    mutable std::string display{};
    std::vector<uint8_t> widths{};
    uint64_t word_ends = 0;
    uint8_t words = 0;
    bool oov = false;
    bool open_tail_typo = false;

    bool operator<(const Path &rhs) const {
        return std::tie(cost, text, reading) < std::tie(rhs.cost, rhs.text, rhs.reading);
    }
};

static bool chinese_phonetic_language(uint32_t language) {
    return language == VIME_ZH || language == VIME_NINE_KEY ||
           language == VIME_SHUANGPIN || language == VIME_BOPOMOFO ||
           language == VIME_JYUTPING;
}

static size_t utf8_codepoints(std::string_view text) {
    size_t count = 0;
    for (unsigned char b : text)
        if ((b & 0xC0) != 0x80) ++count;
    return count;
}

struct Frame {
    bool separator;
    size_t byte_end;
    std::vector<Path> paths;
    // Retain distinct right classes for the next word even when the visible
    // surfaces are the same. Only the cheapest spelling is shown.
    std::vector<Path> states{};

    void connect(const Dictionary &dictionary, const Path &prefix, const Word &word, uint32_t flags = 0) {
        const auto cost = prefix.cost + word.cost + dictionary.transition(prefix.right, word.left());
        constexpr size_t width = 24;
        if (states.size() == width && states.back().cost < cost) return;
        Path path{cost, prefix.text + std::string(word.text), prefix.reading};
        path.right = word.right();
        path.flags = prefix.flags | flags;
        path.words = uint8_t(std::min<unsigned>(prefix.words + 1, 255));
        path.oov = prefix.oov;
        if (!path.reading.empty()) path.reading += ' ';
        path.reading += word.reading;
        const auto same = std::find_if(states.begin(), states.end(), [&](const Path &item) {
            return item.text == path.text && item.right == path.right;
        });
        if (same != states.end()) {
            if (same->cost <= cost) return;
            states.erase(same);
        }
        states.insert(std::lower_bound(states.begin(), states.end(), path), std::move(path));
        if (states.size() > width) states.pop_back();
    }
    void finish_japanese(const Dictionary &dictionary) {
        std::vector<Path> finished = states;
        for (auto &state : finished) state.cost += dictionary.transition(state.right, 0);
        std::stable_sort(finished.begin(), finished.end());
        for (const auto &state : finished) {
            if (std::none_of(paths.begin(), paths.end(), [&](const auto &p) { return p.text == state.text; }))
                paths.push_back(state);
            if (paths.size() == beam) break;
        }
    }

    void offer(const Path &prefix, const Word &word, uint32_t flags = 0, size_t limit = beam, bool is_oov = false,
               size_t end_pos = 0, bool open_tail = false) {
        const uint32_t cost = prefix.cost + word.cost;
        if (paths.size() == limit && paths.back().cost < cost) return;
        Path path{cost, prefix.text, prefix.reading};
        path.flags = prefix.flags | flags;
        path.word_ends = prefix.word_ends;
        if (end_pos > 0 && end_pos < 64) path.word_ends |= uint64_t{1} << end_pos;
        path.words = uint8_t(std::min<unsigned>(prefix.words + 1, 255));
        path.oov = prefix.oov || is_oov;
        path.open_tail_typo = open_tail;
        if (word.language >= VIME_NINE_KEY && word.language <= VIME_JYUTPING) {
            const size_t count = word.language == VIME_BOPOMOFO ? utf16_length(word.key) : word.key.size();
            path.widths = prefix.widths;
            size_t start = 0;
            for (size_t end = 1; end <= count; ++end) {
                if (end == count || ((word.breaks >> (count - end)) & 1)) {
                    path.widths.push_back(uint8_t(end - start));
                    start = end;
                }
            }
        }
        path.text += word.text;
        if (!path.reading.empty()) path.reading += ' ';
        path.reading += word.reading;
        const auto same = std::find_if(paths.begin(), paths.end(), [&](const Path &p) {
            return p.text == path.text && p.reading == path.reading;
        });
        if (same != paths.end()) {
            if (same->cost <= cost) return;
            paths.erase(same);
        }
        paths.insert(std::lower_bound(paths.begin(), paths.end(), path), std::move(path));
        if (paths.size() > limit) paths.pop_back();
    }
};

// Every start of a Mandarin syllable (z, zh, zho, zhon, zhong).
static const std::unordered_set<std::string> &pinyin_openings() {
    static const auto found = [] {
        std::unordered_set<std::string> all;
        for (auto syllable : pinyin::mandarin_input_syllables())
            for (size_t n = 1; n <= syllable.size(); ++n) all.emplace(syllable.substr(0, n));
        return all;
    }();
    return found;
}

// Lays a reading (ni hao) over the letters typed for it: a syllable typed in
// full takes its letters, an abbreviated one those it shares, the last one
// the rest. Returns the piece ends, or nothing when they do not line up.
// `inner_abbreviation` tells whether a syllable before the last was cut.
static std::vector<size_t> lay_reading(std::string_view typed, std::string_view reading,
                                       bool *inner_abbreviation = nullptr) {
    std::vector<size_t> ends;
    size_t pos = 0;
    if (inner_abbreviation) *inner_abbreviation = false;
    while (!reading.empty()) {
        const auto space = reading.find(' ');
        const auto syllable = reading.substr(0, space);
        reading = space == reading.npos ? std::string_view() : reading.substr(space + 1);
        while (pos < typed.size() && typed[pos] == '\'') ++pos;
        if (syllable.empty() || pos >= typed.size() || typed[pos] != syllable[0]) return {};
        size_t taken = 1;
        if (reading.empty()) taken = typed.size() - pos;
        else {
            while (taken < syllable.size() && pos + taken < typed.size() && typed[pos + taken] == syllable[taken])
                ++taken;
            // Short of the syllable, or a piece that is none (go in go n).
            if (inner_abbreviation && (taken < syllable.size() || !pinyin::mandarin_input_syllables().contains(syllable)))
                *inner_abbreviation = true;
        }
        pos += taken;
        ends.push_back(pos);
    }
    return ends;
}

// A fully spelled first syllable followed by the remaining initials is
// consistent with mixed input when it matches one dictionary entry. Reject
// arbitrary truncated syllables, which may themselves be typing errors.
static bool mixed_initials(std::string_view typed, std::string_view reading) {
    const auto first = reading.find(' ');
    if (first == reading.npos || !typed.starts_with(reading.substr(0, first))) return false;
    typed.remove_prefix(first);
    reading.remove_prefix(first + 1);
    while (!reading.empty()) {
        if (typed.empty() || typed.front() != reading.front() ||
            std::string_view("bcdfghjklmnpqrstwxyz").find(typed.front()) == std::string_view::npos)
            return false;
        typed.remove_prefix(1);
        const auto end = reading.find(' ');
        if (end == reading.npos) return typed.empty();
        reading.remove_prefix(end + 1);
    }
    return false;
}

// Typed letters cut into the fewest full syllables, the last possibly
// unfinished; nothing when they do not read so.
static std::vector<size_t> pinyin_pieces(std::string_view typed, bool open_end = true) {
    const auto &syllables = pinyin::mandarin_input_syllables();
    constexpr size_t none = SIZE_MAX;
    std::vector<size_t> count(typed.size() + 1, none), from(typed.size() + 1, 0);
    count[0] = 0;
    for (size_t end = 1; end <= typed.size(); ++end)
        for (size_t n = 6; n >= 1; --n) {
            if (n > end || count[end - n] == none) continue;
            const auto piece = typed.substr(end - n, n);
            const bool fits = syllables.contains(piece) ||
                              (open_end && end == typed.size() && pinyin_openings().contains(std::string(piece)));
            if (fits && count[end - n] + 1 < count[end]) {
                count[end] = count[end - n] + 1;
                from[end] = end - n;
            }
        }
    if (count[typed.size()] == none) return {};
    std::vector<size_t> ends;
    for (size_t at = typed.size(); at; at = from[at]) ends.push_back(at);
    std::reverse(ends.begin(), ends.end());
    return ends;
}

// Whether letters read as full pinyin syllables, the last one possibly
// unfinished when `open_end`.
static bool reads_as_pinyin(std::string_view text, bool open_end) {
    const auto &syllables = pinyin::mandarin_input_syllables();
    const auto &openings = pinyin_openings();
    std::vector<bool> reach(text.size() + 1);
    reach[0] = true;
    for (size_t end = 1; end <= text.size(); ++end)
        for (size_t n = 1; n <= 6 && n <= end && !reach[end]; ++n)
            reach[end] = reach[end - n] && syllables.contains(text.substr(end - n, n));
    if (reach[text.size()]) return true;
    if (!open_end) return false;
    for (size_t n = 1; n <= 5 && n <= text.size(); ++n)
        if (reach[text.size() - n] && openings.contains(std::string(text.substr(text.size() - n)))) return true;
    return false;
}

// Sentence edits share most of their substrings, including across key events.
// Cache only dictionary edges, never user paths, scores from a previous frame
// or views into the transient spelling. A collision merely repeats a lookup.
struct CorrectionCache {
    struct Edge {
        Word word;
        uint32_t flags;
    };
    struct Slot {
        std::string key;
        std::vector<Edge> best;
    };
    std::vector<Slot> slots;
    std::vector<uint64_t> absent;
    // Separate short and long misses so long edited strings cannot evict
    // common syllables. Twelve nonzero five-bit letters fit in each half.
    struct Miss {
        uint64_t low = 0, high = 0;
        bool operator==(const Miss &) const = default;
    };
    static constexpr size_t bank = 32768; // Two banks total 1 MiB, allocated on first use.
    std::vector<Miss> misses;
    struct Prefix { uint32_t key = 0; bool exists = false; };
    std::vector<Prefix> prefixes;
    bool may_match(const Dictionary &dict, std::string_view q) {
        if (q.size() <= 5) return true;
        const auto head = q.substr(0, 5);
        // Normalized spellings can change the first five letters.
        if (head.find('v') != head.npos || q.substr(0, 7).find("ue") != q.npos ||
            q.substr(0, 7).find("iou") != q.npos) return true;
        uint32_t key = 0;
        for (char c : head) key = key * 27 + (c - 'a' + 1);
        auto &p = prefixes[key % prefixes.size()];
        if (p.key != key) {
            p = {key, false};
            dict.lookup(VIME_ZH, head, false, true, [&](const Word &) { p.exists = true; return false; });
        }
        return p.exists;
    }
    uint32_t mode = 0;
    const std::vector<Edge> &lookup(const Dictionary &dict, std::string_view q, uint32_t options) {
        if (mode != options || slots.empty()) {
            slots.clear();
            slots.resize(4096);
            prefixes.resize(8192);
            absent.resize(8192);
            misses.assign(2 * bank, {});
            mode = options;
        }
        static const std::vector<Edge> empty;
        if (q.size() > 24 && !may_match(dict, q)) return empty;
        const size_t hash = std::hash<std::string_view>{}(q);
        auto &miss = misses[hash % bank + (q.size() > 12 ? bank : 0)];
        Miss code;
        if (q.size() <= 24) {
            for (char c : q.substr(0, 12)) code.low = code.low * 32 + (c - 'a' + 1);
            for (size_t i = 12; i < q.size(); ++i) code.high = code.high * 32 + (q[i] - 'a' + 1);
            if (miss == code) return empty;
        }
        auto &slot = slots[hash % slots.size()];
        if (slot.key == q) return slot.best;
        std::vector<Edge> best;
        auto add = [&](Word w, uint32_t flags) {
            if (!best.empty() && w.cost > best.front().word.cost) return;
            if (!best.empty() && w.cost < best.front().word.cost) best.clear();
            w.key = {}; // Normalized lookups can point at q. Only reading and text are needed.
            // Equal-cost homophones can be numerous. For any fixed prefix,
            // only the first beam distinct suffixes can survive Frame::offer.
            auto key = std::tie(w.text, w.reading);
            auto pos = std::lower_bound(best.begin(), best.end(), key, [](const Edge &e, const auto &value) {
                return std::tie(e.word.text, e.word.reading) < value;
            });
            if (pos != best.end() && std::tie(pos->word.text, pos->word.reading) == key) return;
            if (pos == best.end() && best.size() == beam) return;
            best.insert(pos, {w, flags});
            if (best.size() > beam) best.pop_back();
        };
        if ((options & VIME_INITIALS) && q.size() >= 2 && q.size() <= 24) {
            if (q.size() <= 8) dict.lookup(initials, q, false, false, [&](Word w) {
                w.cost += 4000;
                if (!best.empty() && w.cost > best.front().word.cost) return false;
                add(w, VIME_INITIALS);
                return true;
            });
            if (q.size() >= 3) lookup_mixed_initials(dict, q, 0, [&](Word w) {
                add(w, VIME_INITIALS);
                return true;
            }, absent);
        }
        if ((options & fuzzy_mask) && q.size() <= 18) {
            for (auto alt : fuzzy(dict, q, options)) {
                alt.word.cost += alt.penalty;
                add(alt.word, VIME_FUZZY);
            }
        }
        if (q.size() > 24 || may_match(dict, q)) {
            dict.lookup_keys(VIME_ZH, q, [&](Word w) {
                if (!best.empty() && w.cost > best.front().word.cost) return false;
                add(w, 0);
                return true;
            });
        }
        if (best.empty()) {
            if (q.size() <= 24) miss = code;
            return empty;
        }
        slot.key = q;
        slot.best = std::move(best);
        return slot.best;
    }
};

struct Composition {
    uint32_t options = 0;
    std::optional<Caret> caret;
    std::string fixed_keys;
    // A held Chinese prefix is still marked text. Carry only its canonical
    // reading and surface until the editor accepts the entire composition.
    struct HeldWord { std::string reading, text; bool corrected = false; };
    std::optional<HeldWord> held_word;
    std::vector<Frame> prefix_frames;
    std::optional<KanaInput> japanese;
    std::optional<Hangul> hangul;
    std::optional<English> english;
    void update_english(English state, std::vector<Suggestion> suggestions) {
        std::vector<Path> candidates;
        for (auto &item : suggestions)
            candidates.push_back({item.cost, std::move(item.text), std::move(item.reading), item.flags});
        choices = std::move(candidates);
        english = std::move(state);
    }
    void update_korean(const Dictionary &dict, Hangul next, bool pad) {
        std::vector<Path> candidates;
        for (auto &item : next.compose(dict, pad, !(options & VIME_KOREAN_ONLY))) {
            candidates.push_back({item.cost, std::move(item.text), std::move(item.reading), item.flags});
        }
        choices = std::move(candidates);
        hangul = std::move(next);
    }
    std::vector<Path> choices;
    // Kept with the composition so restoring a selection also restores its scope.
    std::vector<Path> scoped_choices;
    std::vector<Path> jpinyin_prefix_paths;
    uint32_t jpinyin_prefix_consumed = 0;
    mutable std::vector<JapaneseCorrectionMeta> ja_corr_meta;
    bool pinyin_context = false;
    uint32_t date = 0;
    size_t input_size() const { return japanese ? japanese->keys.size() : size(); }
    std::string suffix(uint32_t consumed) const {
        if (hangul || english) return {};
        if (japanese) return encode(std::u32string_view(japanese->keys).substr(consumed));
        return raw.substr(frames[consumed].byte_end);
    }
    std::string raw;
    std::string locked;
    struct Lock { std::string syllable; size_t begin, end, undo_at; };
    std::vector<Lock> locks;

    size_t unlocked() const {
        if (locks.empty()) return 0;
        const auto end = locks.back().end;
        return end + (end < raw.size() && raw[end] == '\'');
    }
    void constrain(Lock item) {
        if (!locked.empty()) locked += ' ';
        locked += item.syllable;
        locks.push_back(std::move(item));
    }
    bool allows(size_t begin, std::string_view reading, size_t end = SIZE_MAX, uint64_t breaks = 0) const {
        for (const auto &lock : locks)
            if (lock.begin < begin && begin < lock.end) return false;
        auto nth_syllable = [](std::string_view rdg, size_t idx) -> std::string_view {
            for (size_t k = 0; k < idx; ++k) {
                const auto sp = rdg.find(' ');
                if (sp == rdg.npos) return {};
                rdg.remove_prefix(sp + 1);
            }
            return rdg.substr(0, rdg.find(' '));
        };
        size_t seq_idx = 0;
        for (const auto &lock : locks) {
            if (lock.begin < begin) continue;
            if (lock.begin >= end) break;
            const bool init_only = lock.syllable.size() == 1 &&
                                   std::string_view("aeo").find(lock.syllable[0]) == std::string_view::npos;
            size_t syl_idx = seq_idx++;
            if (end != SIZE_MAX) {
                if (!init_only && end < lock.end) return true;
                if (lock.begin > begin && !((breaks >> (end - lock.begin)) & 1)) return false;
                syl_idx = 0;
                for (size_t pos = begin + 1; pos <= lock.begin; ++pos)
                    if ((breaks >> (end - pos)) & 1) ++syl_idx;
                if (!init_only) {
                    size_t syl_end = end;
                    for (size_t pos = lock.begin + 1; pos < end; ++pos) {
                        if ((breaks >> (end - pos)) & 1) { syl_end = pos; break; }
                    }
                    if (syl_end != lock.end) return false;
                }
            }
            const auto syl = nth_syllable(reading, syl_idx);
            if (syl.empty()) return false;
            if (init_only ? !syl.starts_with(lock.syllable) : (syl != lock.syllable)) return false;
        }
        return true;
    }
    // Frame zero is the empty path. Each subsequent frame consumes one scalar.
    std::vector<Frame> frames{{0, 0, {{0, "", ""}}}};

    size_t size() const { return hangul ? hangul->count() : frames.size() - 1; }
    size_t cursor() const { return caret ? caret->index : input_size(); }
    const std::string &display() const {
        if (caret) return caret->display;
        if (hangul) return hangul->display;
        return japanese ? japanese->display : raw;
    }

    // Decode the left side independently. Filtering the finished beam would
    // lose ordinary words displaced by corrections or mixed-language paths.
    void prepare_prefix(const Dictionary &dict, uint32_t language, size_t position) {
        if (position && position < size() &&
            (options & (VIME_SPELLING | VIME_MIXED_ENGLISH | fuzzy_mask))) {
            Composition left;
            left.options = options & VIME_INITIALS;
            for (const auto &item : locks)
                if (item.end <= position) left.constrain(item);
            left.raw = raw.substr(0, frames[position].byte_end);
            for (unsigned char c : left.raw) left.extend(dict, language, c); // full pinyin is ASCII
            prefix_frames = std::move(left.frames);
        } else prefix_frames.clear();
    }

    // Keep the display independent of subsequent cursor movement. The winning
    // path gives code widths even when a single word spans several syllables.
    Caret layout(const Dictionary &dict, uint32_t language, size_t position, std::string prefix) const {
        Caret next(std::move(prefix));
        next.original = fixed_keys + raw;
        const bool reading = options & VIME_DISPLAY_READING;
        const bool letters = language == VIME_ZH || language == VIME_NINE_KEY;
        const auto span = [&](size_t first, size_t end) {
            return std::string_view(raw).substr(frames[first].byte_end, frames[end].byte_end - frames[first].byte_end);
        };
        size_t index = 0;
        auto literal = [&] {
            next.literal(span(index, index + 1));
            ++index;
        };
        size_t end = size();
        if (language == VIME_SHUANGPIN && position < end) end = position;
        while (end && (frames[end].paths.empty() ||
               (language == VIME_JYUTPING && end < size() && tone_key(raw[end])))) --end;
        auto cantonese = [&](std::string_view part, size_t width) {
            if (index && !frames[index].separator) next.separate();
            std::string text;
            while (!part.empty()) {
                if (auto tone = take_tone(part)) text += tone;
                else {
                    text += part.front();
                    part.remove_prefix(1);
                }
            }
            next.syllable(text, width, false);
        };
        if (end && (reading || !letters)) {
            const auto &path = frames[end].paths.front();
            std::string_view rest = path.reading;
            for (auto width : path.widths) {
                while (index < end && frames[index + 1].separator) literal();
                if (!width || index + width > end) break;
                auto piece = span(index, index + width);
                if (reading && language == VIME_JYUTPING) {
                    cantonese(piece, width);
                    index += width;
                    continue;
                }
                if (reading) {
                    piece = rest.substr(0, rest.find(' '));
                    if (piece.empty() || piece.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != piece.npos) break;
                    rest.remove_prefix(std::min(rest.size(), piece.size() + 1));
                    if (language == VIME_SHUANGPIN && width == 1) {
                        auto raw_piece = span(index, index + 1);
                        if (!raw_piece.empty()) {
                            auto ini = dict.scheme_initial(raw_piece[0]);
                            piece = ini.empty() ? raw_piece : ini;
                        }
                    } else if (language == VIME_NINE_KEY && piece.size() > width) {
                        piece = piece.substr(0, width);
                    }
                    if (index && !frames[index].separator) next.separate();
                }
                next.syllable(piece, width, letters);
                index += width;
            }
        }
        while (index < size()) {
            if (letters || frames[index + 1].separator) {
                literal();
                continue;
            }
            const bool mixed_tail = end > 0 && (frames[end].paths.front().flags & VIME_MIXED_ENGLISH) &&
                                    frames[end].paths.front().widths.empty();
            if (reading && language == VIME_SHUANGPIN && position == size() &&
                (mixed_tail || (size() - index >= 2 && !dict.scheme_valid_pairs(span(index, size()))))) {
                if (index && !frames[index].separator) next.separate();
                while (index < size()) {
                    if (frames[index + 1].separator) literal();
                    else {
                        next.syllable(span(index, index + 1), 1, false);
                        ++index;
                    }
                }
                break;
            }
            // An incomplete code on the left must never take a key from
            // the next syllable on the right. Flypy uses pairs on each side.
            size_t limit = index < position ? position : size();
            if (language == VIME_SHUANGPIN) limit = std::min(limit, index + 2);
            size_t stop = index + 1;
            while (stop < limit && !frames[stop + 1].separator) ++stop;
            auto piece = span(index, stop);
            if (reading && language == VIME_JYUTPING) {
                cantonese(piece, stop - index);
                index = stop;
                continue;
            }
            if (reading && (position < size() ||
                            (language == VIME_SHUANGPIN && (options & VIME_INITIALS) &&
                             stop - index == 1))) {
                if (index && !frames[index].separator) next.separate();
                if (stop - index == 2) {
                    dict.lookup_keys(language, piece, [&](const Word &word) {
                        piece = word.reading;
                        return false;
                    });
                } else if (language == VIME_SHUANGPIN && stop - index == 1 && !piece.empty()) {
                    auto ini = dict.scheme_initial(piece[0]);
                    if (!ini.empty()) piece = ini;
                }
            }
            next.syllable(piece, stop - index, false);
            index = stop;
        }
        // A tone key terminates its syllable.
        if (language == VIME_BOPOMOFO)
            for (size_t i = 1; i < size(); ++i)
                if (frames[i + 1].separator) next.stops[i].legal = false;
        next.stops[position].legal = true;
        next.place(position);
        return next;
    }

    void map_caret(const Dictionary &dict, uint32_t language, size_t position, std::string prefix) {
        auto next = layout(dict, language, position, std::move(prefix));
        prepare_prefix(dict, language, position);
        caret.emplace(std::move(next));
    }

    size_t before_separator(size_t n) const {
        return n && frames[n].separator ? n - 1 : n;
    }

    void extend(const Dictionary &dictionary, uint32_t language, char32_t key, const KanaInput *input = nullptr,
                const Personal *store = nullptr) {
        const size_t width = key < 128 ? 1 : key < 0x800 ? 2 : key < 0x10000 ? 3 : 4;
        frames.push_back({separator(language, key), frames.back().byte_end + width, {}});
        if (frames.back().separator) return;
        if (language == VIME_JA) {
            for (size_t i = size(); i && size() - i < max_reading; --i) {
                const auto &prev = frames[i - 1];
                const auto &paths = i == 1 ? prev.paths : prev.states;
                if (paths.empty()) continue;
                auto query = std::string_view(raw).substr(prev.byte_end, frames.back().byte_end - prev.byte_end);
                dictionary.lookup(VIME_JA, query, false, false, [&](const Word &word) {
                    for (const auto &prefix : paths)
                        frames.back().connect(dictionary, prefix, word);
                    return true;
                });
                if (store) {
                    for (const auto &word : store->query(VIME_JA, std::string(query))) {
                        if (!(word.flags & VIME_REGISTERED)) continue;
                        for (const auto &prefix : paths)
                            frames.back().connect(dictionary, prefix,
                                                  {VIME_JA, query, query, word.text, 2500u, 0}, VIME_REGISTERED);
                    }
                }
            }
            if (frames.back().states.empty() && japanese_symbol(key)) {
                const auto &prev = frames[size() - 1];
                const auto &prefixes = size() == 1 ? prev.paths : prev.states;
                auto sym = std::string_view(raw).substr(prev.byte_end, frames.back().byte_end - prev.byte_end);
                for (const auto &prefix : prefixes)
                    frames.back().connect(dictionary, prefix, {VIME_JA, sym, sym, sym, 500u, 0});
            }
            if (input && input->ends[size()]) {
                auto end = input->ends[size()];
                auto start = end;
                while (start && end - start < 32) {
                    const auto c = input->keys[start - 1];
                    if (japanese_digit(c)) { --start; continue; }
                    if (!((options & VIME_MIXED_ENGLISH) || (c >= U'a' && c <= U'z')) ||
                        !((c >= U'a' && c <= U'z') || (c >= U'A' && c <= U'Z'))) break;
                    --start;
                }
                for (size_t i = size(); i > 0 && start < end; --i) {
                    const auto begin = input->ends[i - 1];
                    if (!begin && i > 1) continue;
                    if (begin < start) break;
                    const auto &prefixes = i == 1 ? frames[0].paths : frames[i - 1].states;
                    if (prefixes.empty()) continue;
                    const size_t span_len = end - begin;
                    bool span_digits = true, has_upper = false, has_digit = false;
                    char lower_buf[32];
                    for (size_t k = 0; k < span_len; ++k) {
                        const char32_t c = input->keys[begin + k];
                        if (japanese_digit(c)) {
                            has_digit = true;
                            lower_buf[k] = char(c >= U'０' ? '0' + (c - U'０') : c);
                        } else {
                            span_digits = false;
                            if (c >= U'A' && c <= U'Z') {
                                has_upper = true;
                                lower_buf[k] = char(c + ('a' - 'A'));
                            } else {
                                lower_buf[k] = char(c);
                            }
                        }
                    }
                    if (!span_digits && !has_upper && !has_digit && (span_len < 2 || span_len > 20)) continue;
                    uint32_t cost = span_digits ? 1000u : 18000u;
                    bool found_latin = false;
                    const bool pure_unconverted_lower = !has_upper && !has_digit && i - 1 < input->kana.size() &&
                        std::all_of(input->kana.begin() + std::ptrdiff_t(i - 1), input->kana.end(),
                                    [](char32_t ch) { return ch >= U'a' && ch <= U'z'; });
                    if (!span_digits && !has_digit && (options & VIME_MIXED_ENGLISH) &&
                        (has_upper || pure_unconverted_lower)) {
                        dictionary.lookup(latin, {lower_buf, span_len}, false, false, [&](const Word &word) {
                            cost = has_upper ? 4000u : 3000u + word.cost;
                            found_latin = true;
                            return false;
                        });
                    }
                    if (!span_digits && !found_latin) {
                        const bool has_unconverted_ascii = i - 1 < input->kana.size() &&
                            std::any_of(input->kana.begin() + std::ptrdiff_t(i - 1), input->kana.end(),
                                        [](char32_t ch) {
                                            return (ch >= U'a' && ch <= U'z') || (ch >= U'A' && ch <= U'Z');
                                        });
                        if (!has_upper && !has_unconverted_ascii) continue;
                        if (!has_upper && !has_digit) {
                            const bool unconverted_ascii = i - 1 < input->kana.size() && span_len >= 2 &&
                                std::all_of(input->kana.begin() + std::ptrdiff_t(i - 1), input->kana.end(),
                                            [](char32_t ch) { return ch >= U'a' && ch <= U'z'; });
                            if (!unconverted_ascii) continue;
                            cost = 18000u + uint32_t(span_len * 1500u);
                        } else {
                            cost = 12000u + uint32_t(span_len * 500u);
                        }
                    }
                    auto literal = encode(std::u32string_view(input->keys).substr(begin, span_len));
                    for (const auto &prefix : prefixes)
                        frames.back().connect(dictionary, prefix, {VIME_JA, literal, literal, literal, cost, 0},
                                              span_digits ? VIME_LITERAL : VIME_MIXED_ENGLISH);
                }
            }
            frames.back().finish_japanese(dictionary);
            return;
        }
        uint64_t required = 0;
        size_t letters = 0;
        char keys[4 * max_reading];
        auto begin = std::end(keys);
        for (size_t i = size(); i > 0 && letters < max_reading; --i) {
            if (frames[i].separator) {
                required |= uint64_t{1} << letters;
                continue;
            }
            ++letters;
            const auto bytes = frames[i].byte_end - frames[i - 1].byte_end;
            begin -= bytes;
            raw.copy(begin, bytes, frames[i - 1].byte_end);
            const auto &prefixes = frames[before_separator(i - 1)].paths;
            if (prefixes.empty()) continue;
            const std::string_view query(begin, size_t(std::end(keys) - begin));
            const bool free = i - 1 >= unlocked();
            if (std::any_of(query.begin(), query.end(), [](char c) { return c >= 'A' && c <= 'Z'; })) {
                // Words with capitals (Vime, GPT, iPhone, McDonald) stay as
                // typed inside the sentence; avoid splitting inside an all-caps run,
                // and never let an acronym swallow following lowercase pinyin.
                const bool prev_upper = i > 1 && raw[frames[i - 1].byte_end - 1] >= 'A' &&
                                        raw[frames[i - 1].byte_end - 1] <= 'Z';
                const bool starts_upper = query.front() >= 'A' && query.front() <= 'Z';
                const size_t first_upper = query.find_first_of("ABCDEFGHIJKLMNOPQRSTUVWXYZ");
                size_t upper_run = 0;
                while (starts_upper && upper_run < query.size() &&
                       query[upper_run] >= 'A' && query[upper_run] <= 'Z')
                    ++upper_run;
                const bool camel = !starts_upper && first_upper != query.npos && first_upper <= 3 &&
                                   (first_upper == 1 || !reads_as_pinyin(query.substr(0, first_upper), false)) &&
                                   std::all_of(query.begin(), query.end(), [](char c) {
                                       return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
                                   });
                if ((starts_upper || camel) && !prev_upper && free && !required && letters <= 16) {
                    const std::string_view tail = starts_upper ? query.substr(upper_run) : std::string_view{};
                    const bool tail_all_lower = !tail.empty() && std::none_of(tail.begin(), tail.end(), [](char c) {
                        return c >= 'A' && c <= 'Z';
                    });
                    if (starts_upper && upper_run > 1 && !tail.empty() && tail_all_lower &&
                        reads_as_pinyin(tail, true))
                        continue;
                    bool latin_hit = false;
                    if (letters >= 4 && upper_run < query.size() && query.size() <= 64) {
                        char lower_buf[64];
                        for (size_t k = 0; k < query.size(); ++k) {
                            char ch = query[k];
                            lower_buf[k] = (ch >= 'A' && ch <= 'Z') ? char(ch + ('a' - 'A')) : ch;
                        }
                        dictionary.lookup(latin, {lower_buf, query.size()}, false, false, [&](const Word &) {
                            latin_hit = true;
                            return false;
                        });
                    }
                    uint32_t cost = 0;
                    if (starts_upper && upper_run == query.size()) {
                        cost = 5000u + 1200u * uint32_t(letters);
                    } else if (latin_hit) {
                        cost = (starts_upper ? 5000u : 6000u) + 2000u * uint32_t(letters);
                    } else {
                        cost = (starts_upper ? 4500u : 6000u) + 4200u * uint32_t(letters);
                        if (query.back() == 'i' || query.back() == 'u' || query.back() == 'v') cost += 6000u;
                        if (starts_upper && upper_run > 1 && !tail.empty() && tail_all_lower) cost += 18000u;
                    }
                    const size_t anchor = before_separator(i - 1);
                    const bool split_camel =
                        starts_upper && anchor >= 2 &&
                        frames[anchor].byte_end - frames[anchor - 1].byte_end == 1 &&
                        raw[frames[anchor - 1].byte_end] >= 'a' &&
                        raw[frames[anchor - 1].byte_end] <= 'z' &&
                        std::any_of(frames[anchor - 1].paths.begin(), frames[anchor - 1].paths.end(),
                                    [](const Path &p) { return !(p.flags & VIME_SPELLING); });
                    for (const auto &prefix : prefixes) {
                        if (split_camel && (prefix.flags & VIME_SPELLING))
                            continue;
                        frames.back().offer(prefix, {language, query, query, query, cost, 0},
                                            VIME_MIXED_ENGLISH, beam, false, size());
                    }
                }
                continue;
            }
            if ((options & VIME_INITIALS) && free && letters >= 2 && letters <= 24) {
                auto abbreviation = [&](const Word &word) {
                    auto &paths = frames.back().paths;
                    if (paths.size() == beam && word.cost + prefixes.front().cost > paths.back().cost)
                        return true;
                    for (const auto &prefix : prefixes) {
                        frames.back().offer(prefix, word, VIME_INITIALS, beam, false, size());
                    }
                    return true;
                };
                if (language == VIME_SHUANGPIN) {
                    if (dictionary.uses_scheme() && letters <= 4 && query.size() == letters &&
                        query.find_first_not_of("abcdefghijklmnopqrstuvwxyz") == query.npos) {
                        std::vector<std::string> init_keys(1);
                        bool possible = true;
                        for (char ch : query) {
                            const auto ini = dictionary.scheme_initial(ch);
                            std::vector<char> opts;
                            if (!ini.empty()) {
                                opts.push_back(ini[0]);
                                if (dictionary.scheme_initial('a') == "zh" && (ch == 'a' || ch == 'e'))
                                    opts.push_back(ch);
                            } else if (ch != 'i' && ch != 'u' && ch != 'v') {
                                opts.push_back(ch);
                            }
                            if (opts.empty()) {
                                possible = false;
                                break;
                            }
                            if (opts.size() == 1) {
                                for (auto &ik : init_keys) ik.push_back(opts[0]);
                            } else {
                                std::vector<std::string> expanded;
                                for (const auto &ik : init_keys)
                                    for (char o : opts) expanded.push_back(ik + o);
                                init_keys = std::move(expanded);
                            }
                        }
                        const uint64_t expected_breaks = (uint64_t{1} << query.size()) - 2;
                        if (possible && (required & expected_breaks) == required) {
                            auto matches_scheme = [&](std::string_view rdg) {
                                for (size_t k = 0; k < query.size(); ++k) {
                                    const auto sp = rdg.find(' ');
                                    const auto syl = rdg.substr(0, sp);
                                    if (syl.empty()) return false;
                                    const char ch = query[k];
                                    const auto ini = dictionary.scheme_initial(ch);
                                    bool ok = false;
                                    if (!ini.empty()) {
                                        ok = syl.starts_with(ini) ||
                                             (dictionary.scheme_initial('a') == "zh" && (ch == 'a' || ch == 'e') &&
                                              syl[0] == ch);
                                    } else {
                                        ok = syl[0] == ch && !((ch == 'z' || ch == 'c' || ch == 's') &&
                                                               syl.size() > 1 && syl[1] == 'h');
                                    }
                                    if (!ok) return false;
                                    if (sp == rdg.npos) return k + 1 == query.size();
                                    rdg.remove_prefix(sp + 1);
                                }
                                return rdg.empty();
                            };
                            for (const auto &ik : init_keys) {
                                dictionary.lookup(initials, ik, false, false, [&](Word word) {
                                    word.cost += 6000;
                                    auto &paths = frames.back().paths;
                                    if (paths.size() == beam && word.cost + prefixes.front().cost > paths.back().cost)
                                        return false;
                                    if (!matches_scheme(word.reading)) return true;
                                    word.language = VIME_SHUANGPIN;
                                    word.key = query;
                                    word.breaks = expected_breaks;
                                    return abbreviation(word);
                                });
                            }
                        }
                    }
                } else {
                    if (letters <= 8) {
                        dictionary.lookup(initials, query, false, false, [&](Word word) {
                            word.cost += 4000;
                            auto &paths = frames.back().paths;
                            if (paths.size() == beam && word.cost + prefixes.front().cost > paths.back().cost)
                                return false;
                            return (required & word.breaks) != required || abbreviation(word);
                        });
                    }
                    if (letters >= 3) lookup_mixed_initials(dictionary, query, required, abbreviation);
                }
            }
            if ((options & fuzzy_mask) && free && letters <= 18) {
                for (auto alternative : fuzzy(dictionary, query, options)) {
                    if (required &&
                        (alternative.word.key.size() != query.size() || (required & alternative.word.breaks) != required))
                        continue;
                    alternative.word.cost += alternative.penalty;
                    for (const auto &prefix : prefixes) {
                        frames.back().offer(prefix, alternative.word, VIME_FUZZY, beam, false, size());
                    }
                }
            }
            if ((options & VIME_MIXED_ENGLISH) && free && !required &&
                query.size() >= 2 && query.size() <= 32) {
                bool latin_hit = false;
                dictionary.lookup(latin, query, false, false, [&](Word word) {
                    latin_hit = true;
                    word.cost += 9000;
                    for (const auto &prefix : prefixes) {
                        frames.back().offer(prefix, word, VIME_MIXED_ENGLISH, beam, false, size());
                    }
                    return true;
                });
                if (!latin_hit && query.size() >= 3 && query.size() <= 12 &&
                    query.find_first_not_of("abcdefghijklmnopqrstuvwxyz") == query.npos &&
                    query.find_first_of("aeiouy") != query.npos && !reads_as_pinyin(query, true)) {
                    const uint32_t oov_cost = 11000u + 3500u * uint32_t(letters);
                    for (const auto &prefix : prefixes) {
                        frames.back().offer(prefix, {language, query, query, query, oov_cost, 0},
                                            VIME_MIXED_ENGLISH, beam, true, size());
                    }
                }
            }
            dictionary.lookup_keys(language, query,
                              [&](const Word &word) {
                auto &paths = frames.back().paths;
                if (paths.size() == beam && word.cost + prefixes.front().cost > paths.back().cost)
                    return false;
                if (!free && !allows(i - 1, word.reading, size(), word.breaks)) return true;
                if ((required & word.breaks) == required) {
                    for (const auto &prefix : prefixes) {
                        frames.back().offer(prefix, word, 0, beam, false, size());
                    }
                }
                return true;
            }, (options & VIME_INITIALS) != 0);
        }
        if (language == VIME_ZH && (options & VIME_SPELLING)) {
            const size_t end_pos = size();
            const size_t min_start = unlocked();
            std::string chain[4];
            auto emit_phrase = [&](size_t anchor, size_t count, uint32_t penalty, bool tail_open) {
                const auto &prefixes = frames[anchor].paths;
                if (prefixes.empty()) return;
                std::string joined;
                uint64_t expected_breaks = 0;
                for (size_t k = count; k-- > 0;) joined += chain[k];
                size_t prefix_len = 0;
                for (size_t k = count - 1; k > 0; --k) {
                    prefix_len += chain[k].size();
                    expected_breaks |= uint64_t{1} << (joined.size() - prefix_len);
                }
                auto query_word = [&](std::string_view key, uint64_t breaks, uint32_t total_pen) {
                    dictionary.lookup(VIME_ZH, key, false, false, [&](Word word) {
                        auto &paths = frames.back().paths;
                        if (paths.size() == beam &&
                            word.cost + total_pen + prefixes.front().cost > paths.back().cost)
                            return false;
                        if (word.breaks != breaks) return true;
                        word.cost += total_pen;
                        for (const auto &prefix : prefixes)
                            frames.back().offer(prefix, word, VIME_SPELLING, beam, false, end_pos, tail_open);
                        return true;
                    });
                };
                query_word(joined, expected_breaks, penalty);
                if (options & fuzzy_mask) {
                    if (count == 1) {
                        for (const auto &fv : mandarin_syllable_fuzzy(chain[0], options))
                            query_word(fv.syllable, 0, penalty + fv.penalty);
                    } else if (count == 2) {
                        for (const auto &fv : mandarin_syllable_fuzzy(chain[1], options)) {
                            std::string fkey = std::string(fv.syllable) + chain[0];
                            query_word(fkey, uint64_t{1} << chain[0].size(), penalty + fv.penalty);
                        }
                        for (const auto &fv : mandarin_syllable_fuzzy(chain[0], options)) {
                            std::string fkey = chain[1] + std::string(fv.syllable);
                            query_word(fkey, uint64_t{1} << fv.syllable.size(), penalty + fv.penalty);
                        }
                    }
                }
            };
            auto dfs = [&](auto &self, size_t cur_pos, size_t letters_used, int depth, int typo_count,
                           uint32_t pen_sum, bool tail_open) -> void {
                for (size_t len = 1; len <= 7 && len <= cur_pos && letters_used + len <= 24; ++len) {
                    const size_t start = cur_pos - len;
                    if (frames[start + 1].separator) break;
                    const size_t b0 = frames[start].byte_end;
                    const size_t b1 = frames[cur_pos].byte_end;
                    if (b1 - b0 != len) break;
                    const std::string_view piece(raw.data() + b0, len);
                    if (piece.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != piece.npos) break;
                    size_t anchor = start;
                    while (anchor > 0 && frames[anchor].separator) --anchor;
                    if (anchor < min_start) break;

                    if (len <= 6) {
                        if (auto canon = canonical_mandarin_syllable(piece); !canon.empty()) {
                            chain[depth] = std::move(canon);
                            if (typo_count >= 1 && !frames[anchor].paths.empty())
                                emit_phrase(anchor, size_t(depth + 1), pen_sum, tail_open);
                            if (depth + 1 < 4)
                                self(self, anchor, letters_used + len, depth + 1, typo_count, pen_sum, tail_open);
                            continue;
                        }
                    }
                    if (len >= 3 && typo_count < 2) {
                        const auto typos = lookup_syllable_typo(piece);
                        if (typos.empty()) continue;
                        const bool is_open_tail = depth == 0 &&
                            std::string_view("aeiou").find(piece.back()) == std::string_view::npos &&
                            is_valid_mandarin_spelling(piece.substr(0, piece.size() - 1));
                        for (const auto &t : typos) {
                            const uint32_t tier_pen = t.tier == 1 ? 2200u : 3400u;
                            const uint32_t next_pen = pen_sum + tier_pen;
                            const bool next_tail = depth == 0 ? is_open_tail : tail_open;
                            chain[depth].assign(t.canonical);
                            if (!frames[anchor].paths.empty())
                                emit_phrase(anchor, size_t(depth + 1), next_pen, next_tail);
                            if (depth + 1 < 4)
                                self(self, anchor, letters_used + len, depth + 1, typo_count + 1, next_pen, next_tail);
                        }
                    }
                }
            };
            dfs(dfs, end_pos, 0, 0, 0, 0, false);
        }
    }

    // Whole readings one edit from a typo inside a sentence (beiwozhaodoa),
    // which the word lookup above cannot reach: each full-syllable spelling
    // is decoded as a sentence, as the old session had Rime do.
    std::vector<Path> sentence_corrections(const Dictionary &dictionary, uint32_t language,
                                           std::string_view input, CorrectionCache &cache) const {
        std::vector<Path> out;
        if (language != VIME_ZH || input.size() < 4 || input.size() > 48 ||
            input.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != input.npos) return out;
        const bool long_input = input.size() > 14;
        size_t win_lo = 0;
        size_t win_hi = input.size();
        size_t check_from = 0;
        if (long_input) {
            size_t last_good = 0;
            for (size_t p = std::min(input.size(), frames.size() - 1); p > 0; --p) {
                const auto &paths = frames[p].paths;
                if (!paths.empty() && !paths.front().oov && !(paths.front().flags & VIME_MIXED_ENGLISH)) {
                    last_good = p;
                    break;
                }
            }
            const size_t min_lo = last_good > 10 ? last_good - 10 : 0;
            win_lo = input.size() > 14 ? input.size() - 14 : 0;
            if (last_good > 0 && last_good < input.size()) {
                win_lo = min_lo;
                win_hi = std::min(input.size(), std::max(last_good + 6, win_lo + 14));
            }
            for (size_t p = win_lo; p > 0; --p) {
                if (p < frames.size() && !frames[p].paths.empty() && !frames[p].paths.front().oov) {
                    check_from = p;
                    break;
                }
            }
            for (size_t p = win_lo; p < win_hi && check_from == 0; ++p) {
                if (p < frames.size() && !frames[p].paths.empty() && !frames[p].paths.front().oov &&
                    !(frames[p].paths.front().flags & VIME_SPELLING)) {
                    check_from = p;
                    break;
                }
            }
        }
        struct EditCandidate {
            std::string spelling;
            uint32_t penalty;
            size_t diff_at;
        };
        std::vector<EditCandidate> spellings;
        const size_t cap = long_input ? 32 : 24;
        auto add = [&](std::string spelling, uint32_t penalty, size_t diff_at) {
            if (spellings.size() >= cap) return;
            const size_t suffix_start = std::min(check_from, std::min(diff_at, spelling.size()));
            if (!reads_as_pinyin(std::string_view(spelling).substr(suffix_start), true)) return;
            for (const auto &item : spellings) if (item.spelling == spelling) return;
            spellings.push_back({std::move(spelling), penalty, diff_at});
        };
        const std::string original(input);
        const size_t swap_end = std::min(win_hi, original.size() - 1);
        for (size_t i = win_lo; i < swap_end; ++i) {
            if (original[i] == original[i + 1]) continue;
            auto key = original;
            std::swap(key[i], key[i + 1]);
            add(std::move(key), 2000, i);
        }
        if (long_input) {
            for (size_t i = win_lo; i < original.size() && i + 1 < win_hi; ++i)
                add(std::string(original).erase(i, 1), 4200, i);
            for (size_t i = win_lo; i <= win_hi && i <= original.size(); ++i)
                for (char c : std::string_view("aeiouhngr"))
                    add(std::string(original).insert(i, 1, c), 3800, i);
            for (size_t i = win_lo; i < win_hi && i < original.size(); ++i) {
                for (char adjacent : qwerty_neighbors(original[i])) {
                    auto key = original;
                    key[i] = adjacent;
                    add(std::move(key), 3200, i);
                }
            }
        } else {
            for (size_t i = 0; i < original.size(); ++i) {
                for (char adjacent : qwerty_neighbors(original[i])) {
                    auto key = original;
                    key[i] = adjacent;
                    add(std::move(key), 3200, i);
                }
            }
            // Never drop the last letter: it starts the syllable being typed.
            for (size_t i = 0; i + 1 < original.size(); ++i)
                add(std::string(original).erase(i, 1), 4200, i);
            for (size_t i = 0; i <= original.size(); ++i)
                for (char c : std::string_view("aeiouhngr"))
                    add(std::string(original).insert(i, 1, c), 3800, i);
        }
        for (const auto &[spelling, penalty, diff_at] : spellings) {
            const size_t keep = std::min(diff_at, frames.size() - 1);
            const auto opts = options & (VIME_INITIALS | fuzzy_mask);
            // There are no locks, separators or contextual transition costs
            // here. Every continuation adds the same cost to all paths at a
            // boundary. Only minima can win, but keep ties for Frame::offer's
            // text/reading order. Borrow the original, unchanged prefix.
            std::vector<Frame> tail(spelling.size() - keep);
            for (size_t end = keep + 1; end <= spelling.size(); ++end) {
                auto &dest = tail[end - keep - 1];
                for (size_t start = end; start-- > 0;) {
                    const auto &prev = start <= keep ? frames[start].paths : tail[start - keep - 1].paths;
                    if (prev.empty()) continue;
                    auto q = std::string_view(spelling).substr(start, end - start);
                    for (const auto &edge : cache.lookup(dictionary, q, opts)) {
                        if (!dest.paths.empty() && dest.paths.front().cost < prev.front().cost + edge.word.cost) break;
                        for (const auto &prefix : prev) {
                            if (prefix.cost != prev.front().cost) break;
                            dest.offer(prefix, edge.word, edge.flags, beam, false, end);
                        }
                    }
                }
            }
            const auto &last = tail.empty() ? frames[keep].paths : tail.back().paths;
            if (last.empty()) continue;
            auto path = last.front();
            path.cost += penalty;
            path.flags |= VIME_SPELLING;
            path.widths.clear(); // they count the corrected letters, not the typed ones
            path.word_ends = 0;
            const auto same = std::find_if(out.begin(), out.end(), [&](const Path &p) { return p.text == path.text; });
            if (same != out.end()) {
                if (same->cost <= path.cost) continue;
                *same = std::move(path);
                continue;
            }
            out.push_back(std::move(path));
        }
        return out;
    }

    std::vector<Path> japanese_choices(const Dictionary &dictionary, const KanaInput &input,
                                       size_t end, const Personal *store = nullptr) const {
        auto visible = frames[end].paths;
        // A lone, unmatched kana in a contracted range remains unconvertible.
        if (end == 1 && end < input.kana.size() && visible.empty() && !japanese_digit(input.kana[0]))
            return visible;
        const uint32_t sup_options = end == input.kana.size() ? options : (options & ~uint32_t(VIME_PINYIN_KANJI));
        for (auto &extra : supplemental_prefix(dictionary, input, input.ends[end], sup_options, date,
                                               end == input.kana.size() ? pinyin_context : false)) {
            if (std::any_of(visible.begin(), visible.end(), [&](const auto &item) {
                return item.text == extra.text;
            })) continue;
            size_t rank = extra.rank;
            if (extra.flags == VIME_LITERAL && extra.cost >= 12000 && rank == 0 &&
                !visible.empty() && visible[0].cost < 12000) {
                rank = 1;
            }
            size_t pos = std::min(rank, visible.size());
            if ((extra.flags & VIME_PINYIN_KANJI) && extra.rank >= 3 && !visible.empty())
                pos = std::max<size_t>(1u, pos);
            visible.insert(visible.begin() + pos,
                           Path{extra.cost, std::move(extra.text), std::move(extra.reading), extra.flags});
        }
        if (end == input.kana.size() && !pinyin_context &&
            std::none_of(visible.begin(), visible.end(), [](const Path &p) {
                return (p.flags & VIME_PINYIN_KANJI) != 0;
            })) {
            bool has_exact_lexical = false;
            uint32_t best_exact_cost = UINT32_MAX;
            for (const auto &p : visible) {
                if (p.flags & (VIME_MIXED_ENGLISH | VIME_LITERAL | VIME_COMPLETION | VIME_PINYIN_KANJI))
                    continue;
                if (p.oov) continue;
                const bool has_ascii = std::any_of(p.text.begin(), p.text.end(), [](unsigned char ch) {
                    return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z');
                });
                if (has_ascii) continue;
                has_exact_lexical = true;
                best_exact_cost = std::min(best_exact_cost, p.cost);
            }
            const double norm = double(std::max<size_t>(3, input.kana.size()));
            const double original_quality = has_exact_lexical ? (-double(best_exact_cost) / 500.0) / norm : -8.0;
            auto corrs = japanese_corrections(dictionary, input, has_exact_lexical, original_quality, store);
            ja_corr_meta.clear();
            size_t lead_pos = 0;
            size_t tail_pos = std::min<size_t>(1, visible.size());
            for (auto &corr : corrs) {
                if (std::any_of(visible.begin(), visible.end(), [&](const Path &p) {
                        return p.text == corr.text;
                    })) continue;
                if (std::none_of(ja_corr_meta.begin(), ja_corr_meta.end(), [&](const auto &m) {
                        return m.reading == corr.meta.reading;
                    }))
                    ja_corr_meta.push_back(corr.meta);
                const size_t pos = corr.leads ? lead_pos++ : std::min(std::max(tail_pos, lead_pos), visible.size());
                if (corr.leads) tail_pos = std::max(tail_pos + 1, lead_pos);
                else tail_pos = pos + 1;
                visible.insert(visible.begin() + std::min(pos, visible.size()),
                               Path{corr.cost, std::move(corr.text), std::move(corr.reading), VIME_SPELLING});
            }
        } else if (end == input.kana.size()) {
            ja_corr_meta.clear();
        }
        return visible;
    }

    vime_status reshape(const Dictionary &dictionary, uint32_t language, std::u32string keys,
                        const Personal *store = nullptr) {
        KanaInput next;
        next.keys = std::move(keys);
        if (language == VIME_ROMAJI && !(options & VIME_MIXED_ENGLISH)) {
            for (char32_t &c : next.keys)
                if (c >= U'A' && c <= U'Z') c += U'a' - U'A';
        }
        if (!transcribe(next, language == VIME_ROMAJI)) return VIME_INVALID_INPUT;
        size_t common = 0;
        while (japanese && common < next.kana.size() && common < japanese->kana.size() &&
               next.kana[common] == japanese->kana[common] &&
               next.ends[common + 1] == japanese->ends[common + 1]) ++common;
        auto normalized = encode(next.kana);
        // Keep the unchanged lattice. Only the ambiguous tail (nn, kya, etc.)
        // needs decoding again. Preserve the old tail on allocation failure.
        frames.reserve(std::max(frames.size(), next.kana.size() + 1));
        std::vector<Frame> tail;
        tail.reserve(size() - common);
        for (size_t i = common + 1; i < frames.size(); ++i) tail.push_back(std::move(frames[i]));
        frames.resize(common + 1);
        raw.swap(normalized);
        try {
            for (size_t i = common; i < next.kana.size(); ++i)
                extend(dictionary, VIME_JA, next.kana[i], &next, store);
            choices = japanese_choices(dictionary, next, size(), store);
            if (!choices.empty() && (choices[0].flags & VIME_PINYIN_KANJI)) pinyin_context = true;
            scoped_choices.clear();
            jpinyin_prefix_paths.clear();
            jpinyin_prefix_consumed = 0;
            const bool has_full_pinyin = std::any_of(choices.begin(), choices.end(), [](const Path &p) {
                return (p.flags & VIME_PINYIN_KANJI) != 0;
            });
            if (!has_full_pinyin) {
                for (auto &[item, len] : pinyin_prefix_choices(dictionary, next, options, pinyin_context)) {
                    jpinyin_prefix_consumed = len;
                    jpinyin_prefix_paths.push_back(
                        Path{item.cost, std::move(item.text), std::move(item.reading), item.flags});
                }
            }
        } catch (...) {
            raw.swap(normalized);
            frames.resize(common + 1);
            for (auto &frame : tail) frames.push_back(std::move(frame));
            throw;
        }
        japanese.emplace(std::move(next));
        return VIME_OK;
    }

    vime_status append(const Dictionary &dictionary, uint32_t language, std::string_view text, uint32_t elapsed = 100,
                       bool editing = false, const Personal *store = nullptr) {
        if (text.empty() || text.size() > 4 * max_input) return VIME_INVALID_INPUT;
        std::u32string keys;
        if (!decode(text, keys) || input_size() + keys.size() > max_input) return VIME_INVALID_INPUT;
        if (language == VIME_KOREAN || language == VIME_CHEONJIIN) {
            auto next = hangul.value_or(Hangul{});
            for (auto key : keys)
                if (!next.append(key, language == VIME_CHEONJIIN, elapsed)) return VIME_INVALID_INPUT;
            update_korean(dictionary, std::move(next), language == VIME_CHEONJIIN);
            return VIME_OK;
        }
        if (language == VIME_JA || language == VIME_ROMAJI) {
            if (japanese) keys.insert(0, japanese->keys);
            return reshape(dictionary, language, std::move(keys), store);
        }
        bool boundary = !size() || frames.back().separator;
        for (char32_t c : keys) {
            const bool mark = separator(language, c);
            // A capital composes in full pinyin too, kept as typed.
            const bool capital = language == VIME_ZH && (options & VIME_MIXED_ENGLISH) && c >= 'A' && c <= 'Z';
            if (mark ? (boundary && !editing) : !is_key(language, c) && !capital) return VIME_INVALID_INPUT;
            boundary = mark;
        }
        const size_t old = frames.size();
        const size_t length = raw.size();
        try {
            raw.append(text);
            for (auto key : keys) extend(dictionary, language, key);
        } catch (...) {
            raw.resize(length);
            frames.resize(old);
            throw;
        }
        return VIME_OK;
    }
};

// Never let C++ allocation failures cross the C boundary.
template<class F> vime_status guarded(F f) noexcept {
    try { return f(); }
    catch (const std::bad_alloc &) { return VIME_NO_MEMORY; }
    catch (...) { return VIME_INVALID_ARGUMENT; }
}
} // namespace

struct vime_dictionary {
    std::shared_ptr<const vime::Dictionary> data;
};

struct vime_session {
    std::shared_ptr<const vime::Dictionary> dictionary;
    uint32_t language;
    Composition composition;
    uint64_t revision = next_revision.fetch_add(1);
    uint32_t range = 0;
    std::string commit;
    uint32_t script = VIME_ORIGINAL;
    struct DirectEdit { std::string replace, insert; bool ready = true; };
    std::optional<DirectEdit> direct;

    vime_status english_input(std::string_view text, bool erase) {
        auto next = composition.english.value_or(English{});
        DirectEdit edit;
        if (erase) {
            if (next.prefix.empty()) return VIME_OUT_OF_RANGE;
            edit.replace = next.prefix.back();
            next.prefix.pop_back();
        } else {
            std::u32string decoded;
            if (text.empty() || text.size() > 4 * max_input) return VIME_INVALID_INPUT;
            std::string checked(text);
            for (auto &c : checked) if (c == '\n' || c == '\t' || c == '\r') c = ' ';
            if (!decode(checked, decoded) || decoded.size() > max_input) return VIME_INVALID_INPUT;
            edit.insert = text;
            next.type(text);
        }
        composition.update_english(next, next.complete(*dictionary));
        changed();
        direct = std::move(edit);
        return VIME_OK;
    }
    struct Receipt {
        Composition before;
        uint64_t selected_revision;
        uint32_t selected_range;
        std::optional<PersonalKey> selection{};
        uint64_t acknowledgement = 0;
    };
    std::optional<Receipt> receipt;
    std::shared_ptr<Personal> store;
    vime::PersonalFilter personal_filter;
    std::vector<Path> personalized;
    uint32_t personalized_keys = 0;
    struct Ranking {
        using Clock = std::chrono::steady_clock;
        Clock::time_point deadline{};
        uint32_t count = 0;
        bool frozen = false;
    } ranking;

    uint32_t user_language() const {
        if (language == VIME_ROMAJI) return VIME_JA;
        if (language == VIME_CHEONJIIN) return VIME_KOREAN;
        return language;
    }

    std::string user_keys(uint32_t n) const {
        const auto &c = composition;
        if (c.english) return c.english->prefix;
        if (c.hangul) return c.hangul->display;
        if (c.japanese) {
            auto &ends = c.japanese->ends;
            auto it = std::find(ends.begin(), ends.end(), n);
            if (it == ends.end()) return {};
            return c.raw.substr(0, c.frames[it - ends.begin()].byte_end);
        }
        if (n && c.frames[n].separator) --n;
        return c.raw.substr(0, c.frames[n].byte_end);
    }

    const std::string &render(const Path &path) const {
        if (script == VIME_ORIGINAL) return path.text;
        if (path.display.empty()) path.display = convert(*dictionary, path.text, script);
        return path.display;
    }

    std::vector<std::string> syllables(size_t start) const {
        std::vector<std::string> result;
        if (language != VIME_NINE_KEY && language != VIME_ZH) return result;
        if (start >= composition.cursor()) return result;
        auto input = std::string_view(composition.raw).substr(start, composition.cursor() - start);
        const size_t end = std::min<size_t>(6, input.substr(0, input.find("'")).size());
        if (language == VIME_ZH) {
            for (size_t n = end; n > 0; --n) {
                dictionary->lookup(language, input.substr(0, n), false, false, [&](const Word &word) {
                    if (word.reading.size() == n && word.reading.find(' ') == word.reading.npos &&
                        std::find(result.begin(), result.end(), word.reading) == result.end())
                        result.emplace_back(word.reading);
                    return true;
                });
            }
            return result;
        }
        static constexpr std::string_view common[] = {
            "de", "shi", "yi", "bu", "le", "zai", "ren", "you", "wo", "ta", "zhe", "ge", "men",
            "zhong", "lai", "shang", "da", "wei", "he", "guo", "di", "dao", "yao", "jiu", "chu",
            "dui", "sheng", "hui", "ke", "ni", "na", "hao", "mei", "xiang", "ji", "qi", "xin",
            "zi", "ye", "jin", "ri", "ba", "ma", "pa", "fa", "gong", "kan", "jia", "zuo", "nian"
        };
        auto common_rank = [](std::string_view s) -> size_t {
            for (size_t i = 0; i < std::size(common); ++i)
                if (common[i] == s) return i;
            return std::size(common);
        };
        for (size_t n = end; n > 0; --n) {
            std::vector<std::string> group;
            dictionary->lookup(VIME_NINE_KEY, input.substr(0, n), false, false, [&](const Word &word) {
                if (word.reading.size() == n && word.reading.find(' ') == word.reading.npos &&
                    word.reading.find_first_of("aeiouv") != word.reading.npos &&
                    std::find(group.begin(), group.end(), word.reading) == group.end())
                    group.emplace_back(word.reading);
                return true;
            });
            std::sort(group.begin(), group.end(), [&](const std::string &a, const std::string &b) {
                return std::pair{common_rank(a), std::string_view(a)} <
                       std::pair{common_rank(b), std::string_view(b)};
            });
            for (auto &syl : group) {
                if (std::find(result.begin(), result.end(), syl) == result.end())
                    result.push_back(std::move(syl));
            }
        }
        if ((composition.options & VIME_INITIALS) && !input.empty() && input[0] >= '2' && input[0] <= '9') {
            static constexpr std::string_view init_pad[10] = {
                "", "", "bc", "df", "gh", "jkl", "mn", "pqrs", "t", "xzyw"
            };
            for (char ch : init_pad[size_t(input[0] - '0')]) {
                std::string ini(1, ch);
                if (std::find(result.begin(), result.end(), ini) == result.end())
                    result.push_back(std::move(ini));
            }
        }
        return result;
    }

    vime_status lock(std::string_view reading, size_t keep = 0) {
        Composition next;
        next.options = composition.options;
        next.fixed_keys = composition.fixed_keys;
        next.held_word = composition.held_word;
        for (size_t i = 0; i < keep; ++i) next.constrain(composition.locks[i]);
        if (!reading.empty()) {
            const size_t start = keep ? composition.unlocked() : 0;
            const auto available = syllables(start);
            if (std::find(available.begin(), available.end(), reading) == available.end())
                return VIME_INVALID_INPUT;
            // Full pinyin and nine-key each consume one ASCII key per letter.
            const size_t end = start + reading.size();
            if (end > composition.size()) return VIME_INVALID_INPUT;
            next.constrain({std::string(reading), start, end, composition.cursor()});
        }
        const auto status = next.append(*dictionary, language, composition.raw, 100,
                                        composition.caret.has_value(), store.get());
        if (status != VIME_OK) return status;
        if (composition.caret)
            next.map_caret(*dictionary, language, composition.cursor(), composition.caret->prefix);
        composition = std::move(next);
        changed();
        return VIME_OK;
    }

    // Rebuild edits as a transaction: invalid input or allocation failure
    // leaves the display, prefix, locks and outstanding selection intact.
    vime_status edit(std::string_view insertion, bool erase) {
        const auto &old = composition;
        const auto index = old.cursor();
        if (erase && !index) return VIME_OUT_OF_RANGE;
        std::u32string keys;
        if (!erase && (insertion.empty() || insertion.size() > 4 * max_input ||
                       !decode(insertion, keys))) return VIME_INVALID_INPUT;
        const auto start = index - size_t(erase);
        std::u32string original;
        if (old.japanese) original = old.japanese->keys;
        else if (!decode(old.raw, original)) return VIME_INVALID_INPUT;
        if (!erase && language != VIME_JA) {
            bool mark = !index || separator(language, original[index - 1]);
            for (auto c : keys) {
                if (mark && separator(language, c)) return VIME_INVALID_INPUT;
                mark = separator(language, c);
            }
            if (mark && index < original.size() && separator(language, original[index]))
                return VIME_INVALID_INPUT;
        }
        original.replace(start, size_t(erase), keys);
        Composition next;
        next.options = old.options;
        next.date = old.date;
        for (auto lock : old.locks) {
            if (lock.end > start) break;
            if (erase && lock.undo_at > start) --lock.undo_at;
            next.constrain(std::move(lock));
        }
        if (!original.empty()) {
            const auto status = next.append(*dictionary, language, encode(original), 100, true);
            if (status != VIME_OK) return status;
        }
        next.fixed_keys = old.fixed_keys;
        next.held_word = old.held_word;
        next.map_caret(*dictionary, language, start + keys.size(), old.caret ? old.caret->prefix : std::string{});
        if (original.empty() && !next.caret->prefix.empty())
            next.choices.push_back({0, next.caret->prefix, next.caret->prefix, VIME_LITERAL});
        composition = std::move(next);
        changed();
        return VIME_OK;
    }

    void changed(uint32_t limit = 0) {
        receipt.reset();
        direct.reset();
        revision = next_revision.fetch_add(1);
        range = limit;
        ranking = {};
        personalized.clear();
        if (store) {
            // The visible revision stays frozen until another user action.
            try { personalize(); }
            catch (const std::bad_alloc &) { personalized.clear(); }
        }
    }

    // Visit complete paths before prefix conversions. A trailing apostrophe
    // belongs to the consumed prefix, never to the next preedit.
    template<class F> void base(F callback) const {
        if (composition.english) {
            callback(composition.choices, uint32_t(composition.english->prefix.size()));
            return;
        }
        if (composition.hangul) {
            callback(composition.choices, composition.hangul->count());
            return;
        }
        const auto cursor = composition.cursor();
        const auto limit = range ? std::min<size_t>(range, cursor) : cursor;
        if (composition.caret && !composition.size() && !composition.caret->prefix.empty()) {
            callback(composition.choices, 0);
            return;
        }
        if (!limit) return;
        if (composition.japanese) {
            if (!range && !composition.jpinyin_prefix_paths.empty() &&
                composition.jpinyin_prefix_consumed <= limit) {
                if (callback(composition.jpinyin_prefix_paths, composition.jpinyin_prefix_consumed)) return;
            }
            for (size_t i = composition.size(); i; --i) {
                auto consumed = composition.japanese->ends[i];
                if (!consumed || consumed > limit || (range && consumed != limit)) continue;
                const auto &paths = i == composition.size() ? composition.choices :
                                    range ? composition.scoped_choices : composition.frames[i].paths;
                if (i < composition.size() && !range) {
                    for (const auto &path : paths) {
                        if (path.words != 1) continue;
                        if (callback(std::span<const Path>(&path, 1), consumed)) return;
                    }
                    if (!composition.caret) {
                        if (const auto &more = japanese_homophones(i, paths, true);
                            !more.empty() && callback(more, consumed))
                            return;
                    }
                    continue;
                }
                if (callback(paths, consumed)) return;
                if (!composition.caret && (!range || !paths.empty()) && range) {
                    if (const auto &more = japanese_homophones(i, paths, false);
                        !more.empty() && callback(more, consumed))
                        return;
                }
                if (range) return;
            }
            return;
        }
        const auto &frames = composition.prefix_frames.empty() ? composition.frames : composition.prefix_frames;
        const size_t end = limit;
        const bool chinese_phonetic = chinese_phonetic_language(language);
        bool have_group = false;
        const Path *half_path = nullptr;
        size_t half_mid = 0;
        const Path *pre_en_path = nullptr;
        size_t pre_en_mid = 0;
        for (size_t i = composition.before_separator(end); i; --i) {
            // A partial choice must never strand a tone on the right.
            if (language == VIME_JYUTPING && i < composition.size() && tone_key(composition.raw[i])) {
                if (range) return;
                continue;
            }
            const auto &paths = frames[i].paths;
            const bool separator = i < (composition.caret ? limit : cursor) && composition.frames[i + 1].separator;
            if (have_group && chinese_phonetic) {
                // Intermediate Chinese prefixes emit only genuine single-word entries
                // (words == 1) and never leak earlier spelling corrections.
                // Once the user continues spelling an abbreviated initial/syllable
                // (nih + ao, weishenmez + h, weishenmezh + e), skip intermediate
                // VIME_INITIALS matches that would strand the remaining letters.
                const bool check_initials = language == VIME_ZH && (composition.options & VIME_INITIALS) &&
                    i < composition.raw.size() && !separator;
                const uint32_t consumed = uint32_t(i + separator);
                for (const auto &path : paths) {
                    if (path.words != 1 || (path.flags & VIME_SPELLING)) continue;
                    if ((i == half_mid && &path == half_path) || (i == pre_en_mid && &path == pre_en_path)) continue;
                    if (check_initials && (path.flags & VIME_INITIALS)) {
                        std::string_view reading(path.reading);
                        const auto space = reading.rfind(' ');
                        const auto last = space == reading.npos ? reading : reading.substr(space + 1);
                        const auto prefix = std::string_view(composition.raw).substr(0, i);
                        if (last.size() > 1 && !prefix.ends_with(last)) {
                            const char next = composition.raw[i];
                            bool continues = false;
                            const size_t max_tail = std::min(prefix.size(), last.size() - 1);
                            for (size_t t = max_tail; t >= 1; --t) {
                                const auto tail = prefix.substr(prefix.size() - t);
                                if (last.starts_with(tail)) {
                                    std::string extended(tail);
                                    extended.push_back(next);
                                    if (pinyin_openings().contains(extended)) continues = true;
                                    break;
                                }
                            }
                            if (continues) continue;
                        }
                    }
                    if (callback(std::span<const Path>(&path, 1), consumed)) return;
                }
                continue;
            }
            const Path *lead = nullptr;
            if (const auto &merged = completions(i); !merged.empty()) {
                have_group = true;
                lead = &merged.front();
                if (callback(merged, uint32_t(i + separator))) return;
            } else if (!paths.empty()) {
                have_group = true;
                lead = &paths.front();
                if (callback(paths, uint32_t(i + separator))) return;
            }
            if (const auto &more = homophones(i, paths); !more.empty() && callback(more, uint32_t(i + separator)))
                return;
            if (range) return;
            // For a long Chinese multi-word sentence (>=6 chars, >=3 words), emit at most
            // one natural half-sentence along an exact word boundary of the lead path.
            if (chinese_phonetic && lead && lead->words >= 3 && lead->word_ends && !(lead->flags & VIME_SPELLING)) {
                const size_t lead_chars = utf8_codepoints(lead->text);
                if (lead_chars >= 6) {
                    const Path *best = nullptr;
                    size_t best_mid = 0;
                    uint64_t best_dist = UINT64_MAX;
                    for (size_t mid = 1; mid < i && mid < 64; ++mid) {
                        if (!((lead->word_ends >> mid) & 1)) continue;
                        if (language == VIME_JYUTPING && mid < composition.size() && tone_key(composition.raw[mid]))
                            continue;
                        for (const auto &candidate : frames[mid].paths) {
                            if (candidate.words <= 1 || (candidate.flags & VIME_SPELLING)) continue;
                            if (!lead->text.starts_with(candidate.text)) continue;
                            if (!candidate.reading.empty() && lead->reading != candidate.reading &&
                                !(lead->reading.size() > candidate.reading.size() &&
                                  lead->reading.starts_with(candidate.reading) &&
                                  lead->reading[candidate.reading.size()] == ' '))
                                continue;
                            const size_t chars = utf8_codepoints(candidate.text);
                            if (chars < 2 || chars + 2 > lead_chars) continue;
                            const uint64_t dist = mid * 2 >= i ? uint64_t(mid * 2 - i) : uint64_t(i - mid * 2);
                            if (dist < best_dist) {
                                best_dist = dist;
                                best = &candidate;
                                best_mid = mid;
                            }
                            break;
                        }
                    }
                    if (best) {
                        half_path = best;
                        half_mid = best_mid;
                        const bool half_sep = best_mid < (composition.caret ? limit : cursor) &&
                                              composition.frames[best_mid + 1].separator;
                        if (callback(std::span<const Path>(best, 1), uint32_t(best_mid + half_sep))) return;
                    }
                    if (language == VIME_ZH && (lead->flags & VIME_MIXED_ENGLISH)) {
                        for (size_t mid = std::min<size_t>(i, 64) - 1; mid > 0; --mid) {
                            if (mid == half_mid || !((lead->word_ends >> mid) & 1)) continue;
                            for (const auto &candidate : frames[mid].paths) {
                                if (candidate.words <= 1 || (candidate.flags & (VIME_SPELLING | VIME_MIXED_ENGLISH)))
                                    continue;
                                if (!lead->text.starts_with(candidate.text)) continue;
                                if (!candidate.reading.empty() && lead->reading != candidate.reading &&
                                    !(lead->reading.size() > candidate.reading.size() &&
                                      lead->reading.starts_with(candidate.reading) &&
                                      lead->reading[candidate.reading.size()] == ' '))
                                    continue;
                                pre_en_path = &candidate;
                                pre_en_mid = mid;
                                const bool pre_sep = mid < (composition.caret ? limit : cursor) &&
                                                     composition.frames[mid + 1].separator;
                                if (callback(std::span<const Path>(pre_en_path, 1), uint32_t(mid + pre_sep))) return;
                                mid = 1;
                                break;
                            }
                        }
                    }
                }
            }
        }
    }

    void personalize() {
        if (composition.cursor() < composition.input_size()) return;
        auto n = composition.english ? composition.english->prefix.size() : composition.cursor();
        if (range) n = std::min<size_t>(n, range);
        if (!n) return;
        const auto keys = user_keys(uint32_t(n));
        auto entries = composition.hangul
            ? store->query_prefix(VIME_KOREAN, Hangul::jamo_reading(composition.hangul->display))
            : store->query(user_language(), keys);
        if (entries.empty()) return;
        // The same key pair can refer to different syllables across schemes.
        // Explicit shortcuts remain literal. Only replay learned readings that
        // still map to the keys being typed.
        if (language == VIME_SHUANGPIN && dictionary->uses_scheme()) {
            auto compact = keys;
            std::erase(compact, '\'');
            std::erase_if(entries, [&](const auto &word) {
                return word.flags == VIME_LEARNED && dictionary->encode_reading(word.reading) != compact;
            });
            if (entries.empty()) return;
        }
        personalized_keys = uint32_t(n);
        auto add = [&](Path path) {
            if (std::none_of(personalized.begin(), personalized.end(), [&](const auto &previous) {
                return previous.text == path.text &&
                       (composition.hangul || previous.reading == path.reading);
            })) personalized.push_back(std::move(path));
        };
        std::vector<Suggestion> tentative_oov;
        for (auto &word : entries) {
            if (!composition.allows(0, word.reading)) continue;
            if (word.flags == VIME_SHORTCUT && n != composition.input_size()) continue;
            const bool prefix_match = composition.hangul ? (word.text != composition.hangul->display)
                                                         : ((word.flags & VIME_COMPLETION) != 0);
            if (personal_filter && !personal_filter(word.text, word.flags, prefix_match)) continue;
            if (composition.hangul && word.flags == VIME_LEARNED && word.cost >= 1000) {
                bool in_lexicon = false;
                dictionary->lookup(VIME_KOREAN, word.reading, false, false, [&](const Word &w) {
                    if (w.text == word.text) {
                        in_lexicon = true;
                        return false;
                    }
                    return true;
                });
                if (!in_lexicon) {
                    tentative_oov.push_back(std::move(word));
                    continue;
                }
            }
            add({word.cost, std::move(word.text), std::move(word.reading), word.flags});
        }
        if (personalized.empty() && tentative_oov.empty()) return;
        base([&](const auto &paths, uint32_t length) {
            if (length != n) return false;
            for (const auto &path : paths) add(path);
            return true;
        });
        for (auto &word : tentative_oov)
            add({word.cost, std::move(word.text), std::move(word.reading), word.flags});
    }

    // The decoder keeps eight paths per position, enough for the strip but
    // not for the panel, where every character of a syllable is expected.
    // List the words that spell exactly the whole input after them. Only the
    // whole input: a list per prefix would cost every key a lookup per
    // position, though only the panel reads past the first few.
    static constexpr size_t whole_homophones = 256;
    mutable uint64_t homophone_revision = 0;
    mutable std::vector<std::optional<std::vector<Path>>> homophone_cache;
    mutable uint64_t ja_homophone_revision = 0;
    mutable std::vector<std::optional<std::vector<Path>>> ja_homophone_cache;

    const std::vector<Path> &japanese_homophones(size_t i, std::span<const Path> shown,
                                                 bool single_word_only = false) const {
        static const std::vector<Path> none;
        const auto &c = composition;
        if (!c.japanese || c.caret || !c.prefix_frames.empty() || !i || i > c.size() || i > c.japanese->kana.size())
            return none;
        if (ja_homophone_revision != revision || ja_homophone_cache.size() != c.frames.size()) {
            ja_homophone_cache.assign(c.frames.size(), std::nullopt);
            ja_homophone_revision = revision;
        }
        auto &slot = ja_homophone_cache[i];
        if (slot) return *slot;
        slot.emplace();
        const std::u32string_view prefix(c.japanese->kana.data(), i);
        for (char32_t ch : prefix) {
            if ((ch >= U'a' && ch <= U'z') || (ch >= U'A' && ch <= U'Z') ||
                ch == U'\'' || ch == U'ü' || ch == U'Ü')
                return *slot;
        }
        const std::string reading = encode(prefix);
        if (reading.empty()) return *slot;
        auto seen = [&](std::string_view text) {
            return std::any_of(shown.begin(), shown.end(), [&](const Path &p) {
                       return (!single_word_only || p.words == 1) && p.text == text;
                   }) ||
                   std::any_of(slot->begin(), slot->end(), [&](const Path &p) { return p.text == text; });
        };
        std::vector<Path> pool;
        dictionary->lookup(VIME_JA, reading, false, false, [&](const Word &word) {
            if (seen(word.text)) return true;
            const uint32_t cost = dictionary->transition(0, word.left()) + word.cost +
                                  dictionary->transition(word.right(), 0);
            pool.push_back({cost, std::string(word.text), reading, 0, word.right(), {}, {}, 1});
            return pool.size() < 256;
        });
        if (store) {
            for (const auto &word : store->query(VIME_JA, reading)) {
                if (!(word.flags & (VIME_REGISTERED | VIME_LEARNED)) || seen(word.text)) continue;
                pool.push_back({word.cost, word.text, reading, word.flags, 0, {}, {}, 1});
            }
        }
        if (range && pool.empty() && i >= 2 && i <= 8) {
            auto is_pure_kanji = [](std::string_view utf8) {
                std::u32string chars;
                if (utf8.empty() || !decode(utf8, chars)) return false;
                return std::all_of(chars.begin(), chars.end(), [](char32_t ch) {
                    return (ch >= 0x4E00 && ch <= 0x9FFF) || ch == U'々';
                });
            };
            struct HalfWord { uint32_t left, right, edge_cost; std::string text; };
            for (size_t k = 1; k < i; ++k) {
                if (!c.japanese->ends[k]) continue;
                const std::string l_rdg = encode(prefix.substr(0, k));
                const std::string r_rdg = encode(prefix.substr(k));
                std::vector<HalfWord> lhs, rhs;
                dictionary->lookup(VIME_JA, l_rdg, false, false, [&](const Word &w) {
                    if (is_pure_kanji(w.text))
                        lhs.push_back({w.left(), w.right(),
                                       dictionary->transition(0, w.left()) + w.cost, std::string(w.text)});
                    return lhs.size() < 64;
                });
                if (lhs.empty()) continue;
                dictionary->lookup(VIME_JA, r_rdg, false, false, [&](const Word &w) {
                    if (is_pure_kanji(w.text))
                        rhs.push_back({w.left(), w.right(),
                                       w.cost + dictionary->transition(w.right(), 0), std::string(w.text)});
                    return rhs.size() < 64;
                });
                if (rhs.empty()) continue;
                std::sort(lhs.begin(), lhs.end(),
                          [](const HalfWord &a, const HalfWord &b) { return a.edge_cost < b.edge_cost; });
                std::sort(rhs.begin(), rhs.end(),
                          [](const HalfWord &a, const HalfWord &b) { return a.edge_cost < b.edge_cost; });
                if (lhs.size() > 16) lhs.resize(16);
                if (rhs.size() > 16) rhs.resize(16);
                const std::string compound_rdg = l_rdg + ' ' + r_rdg;
                for (const auto &l : lhs) {
                    for (const auto &r : rhs) {
                        std::string surface = l.text + r.text;
                        if (std::any_of(shown.begin(), shown.end(), [&](const Path &p) { return p.text == surface; }))
                            continue;
                        const uint32_t total = l.edge_cost + dictionary->transition(l.right, r.left) + r.edge_cost;
                        auto same = std::find_if(pool.begin(), pool.end(),
                                                 [&](const Path &p) { return p.text == surface; });
                        if (same != pool.end()) {
                            if (total < same->cost) {
                                same->cost = total;
                                same->reading = compound_rdg;
                                same->right = r.right;
                            }
                        } else {
                            pool.push_back({total, std::move(surface), compound_rdg, 0, r.right, {}, {}, 2});
                        }
                    }
                }
            }
        }
        std::sort(pool.begin(), pool.end());
        const size_t cap = i == c.size() ? 128 : 40;
        for (auto &item : pool) {
            if (seen(item.text)) continue;
            slot->push_back(std::move(item));
            if (slot->size() >= cap) break;
        }
        if (i < c.size() && (!shown.empty() || !slot->empty())) {
            if (!seen(reading)) slot->push_back({18000, reading, reading, 0});
            std::u32string kata_chars(prefix);
            for (char32_t &ch : kata_chars) if (ch >= U'ぁ' && ch <= U'ゖ') ch += 0x60;
            auto kata = encode(kata_chars);
            if (!kata.empty() && !seen(kata)) slot->push_back({18100, std::move(kata), reading, 0});
        }
        return *slot;
    }

    const std::vector<Path> &homophones(size_t i, std::span<const Path> shown) const {
        static const std::vector<Path> none;
        const auto &c = composition;
        if (c.japanese || c.hangul || c.english || c.cursor() < c.size() || !c.prefix_frames.empty() ||
            i == 0 || i != c.size())
            return none;
        if (homophone_revision != revision || homophone_cache.size() != c.frames.size()) {
            homophone_cache.assign(c.frames.size(), std::nullopt);
            homophone_revision = revision;
        }
        auto &slot = homophone_cache[i];
        if (slot) return *slot;
        slot.emplace();
        for (size_t k = 1; k <= i; ++k) if (c.frames[k].separator) return *slot;
        const size_t limit = whole_homophones;
        Frame scratch{false, 0, {}};
        const auto &empty = c.frames.front().paths.front();
        size_t visited = 0;
        dictionary->lookup_keys(language, std::string_view(c.raw).substr(0, c.frames[i].byte_end),
                                [&](const Word &word) {
            if (!c.locks.empty() && !c.allows(0, word.reading)) return true;
            if (std::none_of(shown.begin(), shown.end(), [&](const Path &p) {
                    return p.text == word.text && p.reading == word.reading; }))
                scratch.offer(empty, word, 0, limit);
            return ++visited < 4096;
        }, (c.options & VIME_INITIALS) != 0);
        *slot = std::move(scratch.paths);
        return *slot;
    }

    // A trailing initial or unfinished syllable (s, sh, be) reads as the
    // start of a syllable, as Rime does: 是 for s, 今天他 for jintiant. Only
    // the shown list gets these, never the paths later keys extend. The
    // result is the whole list for position i, merged by cost so a spelled
    // word still outranks a guessed syllable, and cached because locate()
    // hands out pointers into it.
    static constexpr uint32_t completion_penalty = 4000;
    mutable uint64_t completion_revision = 0;
    mutable CorrectionCache correction_cache;
    mutable std::optional<std::vector<Path>> completion_cache;

    const std::vector<Path> &completions(size_t i) const {
        static const std::vector<Path> none;
        const auto &c = composition;
        if (language != VIME_ZH || !(c.options & (VIME_INITIALS | VIME_SPELLING)) || c.japanese || c.hangul ||
            c.english || c.cursor() < c.size() || !c.locks.empty() || !c.prefix_frames.empty() ||
            i == 0 || i != c.size())
            return none;
        if (completion_revision != revision || !completion_cache) {
            completion_cache.emplace();
            completion_revision = revision;
            Frame scratch{false, 0, {}};
            if (c.options & VIME_INITIALS) {
                const auto &syllables = pinyin::mandarin_syllables();
                constexpr size_t longest = 5;  // "zhuan" is the longest unfinished start.
                for (size_t k = i; k-- > 0 && i - k <= longest;) {
                    if (c.frames[k + 1].separator) break;
                    const auto piece = std::string_view(c.raw).substr(c.frames[k].byte_end,
                                                                      c.frames[i].byte_end - c.frames[k].byte_end);
                    if (piece.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != piece.npos) break;
                    if (syllables.contains(piece)) continue;
                    const auto &prefixes = c.frames[k].paths;
                    if (prefixes.empty()) continue;
                    const size_t heads = std::min<size_t>(prefixes.size(), 3);
                    for (const auto &syllable : syllables) {
                        if (!syllable.starts_with(piece)) continue;
                        dictionary->lookup_keys(language, syllable, [&](Word word) {
                            // One character: one lead byte, the rest continuation bytes.
                            if (std::count_if(word.text.begin(), word.text.end(),
                                              [](unsigned char b) { return (b & 0xC0) != 0x80; }) != 1)
                                return true;
                            word.cost += completion_penalty;
                            for (size_t h = 0; h < heads; ++h)
                                scratch.offer(prefixes[h], word, VIME_INITIALS, beam, false, i);
                            return true;
                        });
                    }
                }
            }
            std::vector<Path> merged;
            if (!scratch.paths.empty()) {
                merged = c.frames[i].paths;
                for (auto &path : scratch.paths) {
                    auto same = std::find_if(merged.begin(), merged.end(),
                                             [&](const Path &p) { return p.text == path.text; });
                    if (same == merged.end()) merged.push_back(std::move(path));
                    else if (path.cost < same->cost) *same = std::move(path);
                }
                std::stable_sort(merged.begin(), merged.end());
                if (merged.size() > beam) merged.resize(beam);
            }
            const auto typed = std::string_view(c.raw).substr(0, c.frames[i].byte_end);
            const bool capitals = std::any_of(typed.begin(), typed.end(), [](char ch) {
                return ch >= 'A' && ch <= 'Z';
            });
            const bool open_py = reads_as_pinyin(typed, true);
            const bool full_syl = reads_as_pinyin(typed, false);
            const bool double_vowel_end = typed.size() >= 2 && typed.back() == typed[typed.size() - 2] &&
                                          (typed.back() == 'a' || typed.back() == 'e' || typed.back() == 'o');
            const bool has_clean_exact = std::any_of(c.frames[i].paths.begin(), c.frames[i].paths.end(),
                                                     [](const Path &p) {
                return !p.oov && !(p.flags & (VIME_SPELLING | VIME_MIXED_ENGLISH));
            });
            if (!scratch.paths.empty() && !merged.empty()) {
                merged.erase(std::remove_if(merged.begin(), merged.end(),
                                            [](const Path &p) { return p.open_tail_typo; }),
                             merged.end());
            }
            if (full_syl && has_clean_exact && !double_vowel_end) {
                if (merged.empty()) merged = c.frames[i].paths;
                merged.erase(std::remove_if(merged.begin(), merged.end(),
                                            [](const Path &p) { return (p.flags & VIME_SPELLING) != 0; }),
                             merged.end());
            }
            if ((c.options & VIME_SPELLING) && c.size() <= 48 && c.locked.empty() &&
                typed.size() >= 4 && !capitals) {
                const auto &non_spelling = merged.empty() ? c.frames[i].paths : merged;
                const auto &frames_top = c.frames[i].paths;
                const bool all_oov = !frames_top.empty() && std::all_of(frames_top.begin(), frames_top.end(),
                                                                        [](const Path &p) { return p.oov; });
                const Path *best_plain = nullptr;
                for (const auto &p : non_spelling) {
                    if (!p.oov && !(p.flags & VIME_MIXED_ENGLISH)) {
                        best_plain = &p;
                        break;
                    }
                }
                const bool exact_word = full_syl && !frames_top.empty() && !all_oov && frames_top.front().words == 1 &&
                                        !(frames_top.front().flags & VIME_SPELLING);
                const bool strong_prefix = open_py && !full_syl && best_plain && best_plain->words == 1 &&
                                           best_plain->cost < 13500;
                // PinyinSpellingCorrection.wantsCorrection limits a complete
                // sentence reading to four syllables within 4...14 letters.
                // Preserve the decoder's fallback when no Chinese path survived.
                const bool short_input = c.size() <= 14;
                const bool run_short = short_input && !exact_word && !strong_prefix &&
                    (!full_syl || !best_plain || pinyin_pieces(typed, false).size() <= 4);
                const bool run_long = !short_input && !exact_word && !strong_prefix &&
                    (!full_syl || frames_top.empty() || all_oov || !best_plain ||
                     (best_plain->flags & VIME_INITIALS) || best_plain->cost > uint32_t(typed.size() * 1100));
                if (run_short || run_long) {
                    std::vector<Path> corrs;
                    const auto &root = c.frames.front().paths.front();
                    auto add_corr = [&](Path candidate) {
                        if (std::any_of(non_spelling.begin(), non_spelling.end(), [&](const Path &p) {
                                return !p.oov && p.text == candidate.text;
                            }))
                            return;
                        auto same = std::find_if(corrs.begin(), corrs.end(), [&](const Path &p) {
                            return p.text == candidate.text;
                        });
                        if (same == corrs.end()) corrs.push_back(std::move(candidate));
                        else if (candidate.cost < same->cost) *same = std::move(candidate);
                    };
                    if (short_input) {
                        for (auto correction : corrections(*dictionary, typed, !open_py || full_syl)) {
                            if (full_syl && best_plain && (correction.word.text.size() <= 3 || correction.word.cost >= 13000))
                                continue;
                            Frame tmp{false, 0, {}};
                            correction.word.cost += correction.penalty;
                            tmp.offer(root, correction.word, VIME_SPELLING, 1);
                            if (!tmp.paths.empty()) add_corr(std::move(tmp.paths.front()));
                        }
                        if (!open_py) {
                            for (auto &spath : c.sentence_corrections(*dictionary, language, typed, correction_cache))
                                add_corr(std::move(spath));
                        }
                    } else {
                        for (auto &spath : c.sentence_corrections(*dictionary, language, typed, correction_cache)) {
                            if (!best_plain || (best_plain->flags & VIME_INITIALS) ||
                                spath.cost + 1500u < best_plain->cost)
                                add_corr(std::move(spath));
                        }
                    }
                    if (!corrs.empty()) {
                        std::stable_sort(corrs.begin(), corrs.end());
                        if (corrs.size() > 2) corrs.resize(2);
                        if (merged.empty()) merged = non_spelling;
                        if (short_input) {
                            auto clean_it = std::find_if(merged.begin(), merged.end(), [](const Path &p) {
                                return !p.oov && !(p.flags & VIME_SPELLING);
                            });
                            if (open_py && clean_it != merged.end()) {
                                if (clean_it != merged.begin()) std::rotate(merged.begin(), clean_it, clean_it + 1);
                                for (auto &item : corrs) {
                                    item.cost = std::max(item.cost, merged.front().cost + 1);
                                    auto dup = std::find_if(merged.begin(), merged.end(),
                                                            [&](const Path &p) { return p.text == item.text; });
                                    if (dup == merged.end()) merged.push_back(std::move(item));
                                    else if (item.cost < dup->cost) *dup = std::move(item);
                                }
                                if (merged.size() > 1) std::stable_sort(merged.begin() + 1, merged.end());
                            } else if (!merged.empty() && (merged.front().flags & VIME_SPELLING)) {
                                for (auto &item : corrs) {
                                    auto dup = std::find_if(merged.begin(), merged.end(),
                                                            [&](const Path &p) { return p.text == item.text; });
                                    if (dup == merged.end()) merged.push_back(std::move(item));
                                    else if (item.cost < dup->cost) *dup = std::move(item);
                                }
                                std::stable_sort(merged.begin(), merged.end());
                            } else {
                                const bool has_non_oov = std::any_of(merged.begin(), merged.end(),
                                                                     [](const Path &p) { return !p.oov; });
                                const bool abbreviation = !merged.empty() && merged.front().words == 1 &&
                                    (merged.front().flags & VIME_INITIALS) && mixed_initials(typed, merged.front().reading);
                                bool cut = false;
                                if (!merged.empty() && !open_py && !merged.front().oov && !abbreviation &&
                                    !(merged.front().flags & VIME_MIXED_ENGLISH))
                                    lay_reading(typed, merged.front().reading, &cut);
                                const size_t pos = (!has_non_oov || cut) ? 0u : std::min<size_t>(1, merged.size());
                                for (size_t k = 0; k < corrs.size(); ++k) {
                                    auto item = std::move(corrs[k]);
                                    if (pos == 0 && !merged.empty()) {
                                        const uint32_t anchor = merged.front().cost;
                                        item.cost = std::min(item.cost, anchor > 0 ? anchor - 1 : 0);
                                    } else if (pos > 0) {
                                        item.cost = std::max(item.cost, merged.front().cost + 1 + uint32_t(k));
                                    }
                                    merged.insert(merged.begin() + std::ptrdiff_t(std::min(pos + k, merged.size())),
                                                  std::move(item));
                                }
                            }
                        } else if (!merged.empty() && (merged.front().flags & VIME_MIXED_ENGLISH)) {
                            for (size_t k = 0; k < corrs.size(); ++k) {
                                auto item = std::move(corrs[k]);
                                item.cost = std::max(item.cost, merged.front().cost + 1 + uint32_t(k));
                                merged.insert(merged.begin() + std::ptrdiff_t(std::min<size_t>(1 + k, merged.size())),
                                              std::move(item));
                            }
                        } else {
                            for (auto &item : corrs) merged.push_back(std::move(item));
                            std::stable_sort(merged.begin(), merged.end());
                        }
                        if (merged.size() > beam) merged.resize(beam);
                    }
                }
            }
            if (!merged.empty()) *completion_cache = std::move(merged);
        }
        return *completion_cache;
    }

    template<class F> void visit(F callback) const {
        if (personalized.empty()) return base(callback);
        if (callback(personalized, personalized_keys)) return;
        base([&](const auto &paths, uint32_t n) {
            return n != personalized_keys && callback(paths, n);
        });
    }

    const Path *locate(uint32_t index, uint32_t &consumed) const {
        const Path *found = nullptr;
        visit([&](const auto &paths, uint32_t n) {
            if (index < paths.size()) {
                consumed = n;
                found = &paths[index];
                return true;
            }
            index -= uint32_t(paths.size());
            return false;
        });
        return found;
    }
};

bool vime::has_scheme(const vime_dictionary *dictionary, std::string_view scheme) {
    if (scheme.empty()) return true;
    bool found = false;
    dictionary->data->lookup(sp_code, scheme, false, false, [&](const Word &) { found = true; return false; });
    return found;
}

// Labels follow the actual two-key spellings in this dictionary, including
// non-default layouts. Probe only single syllables, once per host.
std::vector<std::pair<char, std::string>> vime::shuangpin_hints(const vime_dictionary *dictionary, std::string_view scheme) {
    auto view = *dictionary->data;
    if (!view.select_scheme(scheme)) return {};
    using Label = std::tuple<char, bool, size_t, std::string_view>;
    std::vector<Label> labels;
    for (char first : qwerty) {
        for (char last : std::string_view("abcdefghijklmnopqrstuvwxyz;")) {
            const char code[] = {first, last};
            int remaining = 256;
            view.lookup_keys(VIME_SHUANGPIN, {code, 2}, [&](const Word &w) {
                auto syllable = w.reading;
                if (syllable.size() >= 2 && syllable.find_first_not_of("abcdefghijklmnopqrstuvwxyz") == syllable.npos) {
                    bool retroflex = syllable.starts_with("zh") || syllable.starts_with("ch") || syllable.starts_with("sh");
                    if (retroflex) labels.emplace_back(first, false, 2, syllable.substr(0, 2));
                    const bool vowel = std::string_view("aeo").find(syllable.front()) != std::string_view::npos;
                    if (syllable == "er") {
                        if (first == 'o' || last != 'r') labels.emplace_back(last, true, 2, syllable);
                    } else if (!vowel) {
                        auto final = syllable.substr(retroflex ? 2 : 1);
                        if (final.size() > 1 && final.front() != 'v')
                            labels.emplace_back(last, true, final.size(), final);
                    }
                }
                return --remaining > 0;
            });
        }
    }
    std::sort(labels.begin(), labels.end());
    labels.erase(std::unique(labels.begin(), labels.end()), labels.end());
    std::vector<std::pair<char, std::string>> result;
    for (auto &[key, final, length, text] : labels) {
        if (result.empty() || result.back().first != key) result.emplace_back(key, "");
        auto &hint = result.back().second;
        if (!hint.empty()) hint += ' ';
        hint += text;
    }
    return result;
}

std::pair<std::string, std::string> vime::selection_reading(const vime_session *s, std::string_view text) {
    std::u32string characters;
    if (text.empty() || text.size() > 120 || !decode(text, characters) || characters.size() > 30) return {};
    auto &dict = *s->dictionary;
    if (chinese_layout(s->language)) {
        auto simplified = convert(dict, text, VIME_SIMPLIFIED);
        auto best = retype_scored(dict, VIME_ZH, simplified, true);
        std::u32string simp_chars;
        if (decode(simplified, simp_chars)) {
            const uint32_t char_count = uint32_t(simp_chars.size());
            // Taiwan uses 著 for both 著 and 着. Compare word segmentation and
            // cost when substituting 著 -> 着, keeping 著 on ties or isolated chars.
            size_t pos = 0;
            while ((pos = simplified.find("著", pos)) != simplified.npos) {
                std::string alternate = simplified;
                alternate.replace(pos, 3, "着");
                auto other = retype_scored(dict, VIME_ZH, alternate, true);
                if (!other.keys.empty() &&
                    (best.keys.empty() || other.words < best.words ||
                     (other.words == best.words && other.words < char_count && other.cost < best.cost))) {
                    simplified = std::move(alternate);
                    best = std::move(other);
                }
                pos += 3;
            }
        }
        return {std::move(simplified), std::move(best.keys)};
    }
    if (s->language == VIME_JA || s->language == VIME_ROMAJI) {
        auto reading = retype(dict, VIME_JA, text);
        if (reading.empty() && std::all_of(characters.begin(), characters.end(), [](char32_t c) {
                return (c >= U'ぁ' && c <= U'ゖ') || (c >= U'ァ' && c <= U'ヶ') || c == U'ー';
            })) {
            for (auto &c : characters) if (c >= U'ァ' && c <= U'ヶ') c -= 0x60;
            reading = encode(characters);
        }
        return {std::string(text), std::move(reading)};
    }
    return {};
}

bool vime::pending_learning(const vime_session *s) {
    return s->store && s->receipt && s->receipt->selection && !s->receipt->acknowledgement;
}

vime_status vime::forget_word(vime_session *s, uint64_t revision, uint32_t index) {
    if (!s->store) return VIME_UNSUPPORTED;
    if (s->revision != revision) return VIME_STALE;
    uint32_t consumed;
    const auto *path = s->locate(index, consumed);
    if (!path || !(path->flags & VIME_LEARNED)) return VIME_UNSUPPORTED;
    // Use the dictionary form even when the host displays a script conversion.
    PersonalKey key{s->user_language(),
                  s->composition.hangul ? path->text : s->user_keys(consumed),
                  s->composition.hangul ? Hangul::jamo_reading(path->text) : path->reading,
                  path->text, VIME_LEARNED};
    uint32_t applied = 0;
    auto status = s->store->apply({}, applied, 0, 0, &key);
    if (status == VIME_OK) s->changed(s->range);
    return status;
}

struct vime::DeleteHistory {
    Composition original;
    uint32_t range;
    std::vector<std::string> removed;
};

size_t vime::deleted_count(const DeleteHistory &history) { return history.removed.size(); }

std::shared_ptr<vime::DeleteHistory> vime::begin_steps(vime_session *s) {
    auto result = std::make_shared<DeleteHistory>(DeleteHistory{s->composition, s->range, {}});
    s->receipt.reset();
    return result;
}

// Keep one composition snapshot per gesture. Replaying the retained deletions
// restores locks, kana groups and a caret inside the preedit without guessing
// the inverse of a backspace from the display text.
std::string vime::delete_keys(vime_session *s, DeleteHistory &history, int count) {
    auto &removed = history.removed;
    if (count > 0 && !removed.empty()) {
        const size_t keep = removed.size() - std::min<size_t>(count, removed.size());
        auto original = history.original;
        s->composition = std::move(original);
        s->changed(history.range);
        for (size_t i = 0; i < keep; ++i) {
            auto status = vime_backspace(s);
            if (status != VIME_OK) throw status;
        }
        removed.resize(keep);
    }
    for (; count < 0 && removed.size() < max_input * 2; ++count) {
        auto &c = s->composition;
        std::string caption;
        std::u32string multi_before;
        bool check_hangul = false, check_ja = false;
        if (c.hangul) {
            if (c.hangul->strokes.empty()) break;
            for (const auto &stroke : c.hangul->strokes) multi_before += stroke.key;
            check_hangul = true;
        } else if (c.japanese && !c.caret) {
            if (c.japanese->keys.empty()) break;
            multi_before = c.japanese->keys;
            check_ja = true;
        } else if (!c.locks.empty() && c.cursor() == c.locks.back().undo_at) {
            // A lock release consumes a step without deleting a key.
        } else {
            std::u32string raw;
            if (!decode(c.raw, raw) || !c.cursor() || c.cursor() > raw.size()) break;
            caption = encode({&raw[c.cursor() - 1], 1});
        }
        if (vime_backspace(s) != VIME_OK) break;
        if (check_hangul) {
            const size_t after = c.hangul ? c.hangul->strokes.size() : 0;
            if (after < multi_before.size())
                caption = encode(std::u32string_view(multi_before).substr(after));
        } else if (check_ja) {
            const size_t after = c.japanese ? c.japanese->keys.size() : 0;
            if (after < multi_before.size())
                caption = encode(std::u32string_view(multi_before).substr(after));
        }
        removed.push_back(std::move(caption));
    }
    std::string taken;
    for (auto i = removed.rbegin(); i != removed.rend(); ++i) taken += *i;
    return taken;
}

std::string vime::normalize_pinyin(const vime_dictionary *dictionary, std::string_view input) {
    std::u32string text;
    if (!dictionary || input.empty() || input.size() > 512 || !decode(input, text)) return {};
    std::string normalized, word;
    size_t count = 0;
    text += U' ';
    for (auto ch : text) {
        if (ch >= 'A' && ch <= 'Z') ch += 'a' - 'A';
        if (ch == U'ü' || ch == U'Ü') ch = 'v';
        if (ch == ':' && word.ends_with('u')) { word.back() = 'v'; continue; }
        if (ch >= 'a' && ch <= 'z') { word += char(ch); continue; }
        if (ch != ' ' && ch != '\'' && ch != U'’') return {};
        if (word.empty()) continue;
        if (word.size() > 96) return {};
        std::vector<size_t> best(word.size() + 1, 17), previous(word.size() + 1);
        best[0] = 0;
        for (size_t end = 1; end <= word.size(); ++end) {
            for (size_t i = end > 6 ? end - 6 : 0; i < end; ++i) {
                if (best[i] + 1 >= best[end]) continue;
                auto syllable = std::string_view(word).substr(i, end - i);
                dictionary->data->lookup(VIME_ZH, syllable, false, false, [&](const Word &w) {
                    if (w.reading != syllable) return true;
                    previous[end] = i;
                    best[end] = best[i] + 1;
                    return false;
                });
            }
        }
        count += best.back();
        if (count > 16) return {};
        for (size_t i = previous.back(); i; i = previous[i]) word.insert(i, 1, ' ');
        if (!normalized.empty()) normalized += ' ';
        normalized += word;
        word.clear();
    }
    return normalized;
}

bool vime::plausible_key(const vime_session *s, std::string_view held, char32_t key) {
    if (!s || key < 'a' || key > 'z' || held.size() > 16 ||
        held.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != held.npos) return true;
    auto matches = [&](uint32_t index, std::string_view query) {
        bool found = false;
        s->dictionary->lookup(index, query, false, true, [&](const Word &) { found = true; return false; });
        return found;
    };
    const auto &c = s->composition;
    if (s->language == VIME_KOREAN) {
        std::u32string jamo;
        if (c.hangul) for (auto &stroke : c.hangul->strokes) jamo += stroke.key;
        for (char letter : held) jamo += korean_plain[qwerty.find(letter)];
        if (jamo.empty() || !matches(VIME_KOREAN, encode(jamo))) return true;
        jamo += korean_plain[qwerty.find(char(key))];
        return matches(VIME_KOREAN, encode(jamo));
    }
    if (s->language == VIME_ROMAJI) {
        static const auto romaji_syllables = [] {
            std::unordered_set<std::string> set;
            for (std::string_view base : {"a","i","u","e","o","nn","n'","ya","yu","yo","ye","yi",
                                          "wa","wi","wu","we","wo","wyi","wye","wha","whi","whu","whe","who"})
                set.emplace(base);
            for (char ch : std::string_view("kgsztdnhbpmrfvjqclx")) {
                for (char v : std::string_view("aiueo")) {
                    set.emplace(std::string{ch, v});
                    set.emplace(std::string{ch, 'y', v});
                }
            }
            for (std::string_view head : {"sh","ch","ts","th","dh","wh","hw","kw","gw","tw","dw","fw","qw","sw","zw","lw","xw","cy"}) {
                for (char v : std::string_view("aiueo")) set.emplace(std::string(head) + v);
            }
            for (std::string_view small : {"tu","tsu","ka","ke","ya","yu","yo","wa","n"}) {
                set.emplace(std::string("l") + std::string(small));
                set.emplace(std::string("x") + std::string(small));
            }
            return set;
        }();
        static const auto romaji_prefixes = [] {
            std::unordered_set<std::string> pfx;
            for (const auto &w : romaji_syllables)
                for (size_t k = 1; k <= w.size(); ++k) pfx.emplace(w.substr(0, k));
            return pfx;
        }();
        std::string full;
        if (c.japanese) {
            for (char32_t ch : c.japanese->keys) {
                if ((ch >= U'a' && ch <= U'z') || ch == U'-' || ch == U'\'' || ch == U'ー')
                    full.push_back(ch == U'ー' ? '-' : char(ch));
                else return true;
            }
        }
        full.append(held);
        std::vector<bool> reachable(full.size() + 1, false);
        reachable[0] = true;
        auto is_letter = [](char ch) { return ch >= 'a' && ch <= 'z'; };
        constexpr std::string_view not_doubled = "aiueon", not_after_n = "aiueoyn'";
        for (size_t idx = 0; idx < full.size(); ++idx) {
            if (!reachable[idx]) continue;
            const char ch = full[idx];
            if (!is_letter(ch)) { reachable[idx + 1] = true; continue; }
            for (size_t len = 1; len <= 4 && idx + len <= full.size(); ++len)
                if (romaji_syllables.contains(full.substr(idx, len))) reachable[idx + len] = true;
            if (idx + 1 < full.size()) {
                const char next = full[idx + 1];
                if (next == ch && not_doubled.find(ch) == not_doubled.npos) reachable[idx + 1] = true;
                if (ch == 'n' && not_after_n.find(next) == not_after_n.npos) reachable[idx + 1] = true;
            }
        }
        std::vector<std::string> tails;
        for (size_t start = 0; start <= full.size(); ++start) {
            if (!reachable[start]) continue;
            auto tail = full.substr(start);
            if (tail.empty() || romaji_prefixes.contains(tail)) tails.push_back(std::move(tail));
        }
        if (tails.empty()) return true;
        const char next_key = char(key);
        for (const auto &tail : tails) {
            if (romaji_prefixes.contains(tail + next_key)) return true;
            if (tail.size() == 1 && tail[0] == next_key && not_doubled.find(next_key) == not_doubled.npos)
                return true;
            if (tail == "n" && std::string_view("aiueoy").find(next_key) == std::string_view::npos)
                return true;
        }
        return false;
    }
    std::string prefix;
    if (s->language == VIME_ENGLISH && c.english) prefix = c.english->prefix;
    else if (s->language == VIME_ZH && c.cursor() == c.size() && c.locks.empty()) prefix = c.raw;
    else return true;
    prefix.append(held);
    for (auto &ch : prefix) if (ch >= 'A' && ch <= 'Z') ch += 'a' - 'A';
    if (prefix.empty() || prefix.size() > 32 || prefix.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != prefix.npos)
        return true;
    auto possible = [&] {
        return matches(latin, prefix) ||
               (s->language == VIME_ZH && (matches(VIME_ZH, prefix) || reads_as_pinyin(prefix, true)));
    };
    if (!possible()) return true;
    prefix += char(key);
    return possible();
}

vime::WordHints vime::word_hints(const vime_session *s, std::string_view word) {
    return english_word(*s->dictionary, word);
}

vime_status vime::replace_pinyin(vime_session *s, std::string_view keys, std::string_view first) {
    if (s->language != VIME_ZH || keys.empty() || !keys.starts_with(first)) return VIME_INVALID_INPUT;
    return guarded([&]() -> vime_status {
        Composition next;
        next.options = s->composition.options;
        if (!first.empty()) next.constrain({std::string(first), 0, first.size(), keys.size()});
        auto status = next.append(*s->dictionary, VIME_ZH, keys, 100);
        if (status != VIME_OK) return status;
        s->composition = std::move(next);
        s->changed();
        return VIME_OK;
    });
}

uint64_t vime::new_candidate_revision() {
    return next_revision.fetch_add(1);
}

uint64_t vime::candidate_revision(const vime_session *s) {
    return s->revision;
}

uint64_t vime::refresh_candidates(vime_session *s) {
    s->changed(s->range);
    return s->revision;
}

std::string vime::chinese_literal(const vime_session *s) {
    const auto &c = s->composition;
    return c.caret ? c.caret->prefix + c.raw : c.raw;
}

std::string vime::chinese_chosen(const vime_session *s) {
    const auto &c = s->composition;
    return c.caret ? c.caret->prefix : std::string{};
}

size_t vime::chinese_open_keys(const vime_session *s) {
    const auto &c = s->composition;
    std::u32string keys;
    decode(c.caret && !c.caret->prefix.empty() ? c.raw : c.caret ? c.caret->original : c.raw, keys);
    return keys.size();
}

std::string vime::chinese_open_raw(const vime_session *s) {
    if (!s || !chinese_layout(s->language)) return {};
    const auto &c = s->composition;
    if (s->language == VIME_NINE_KEY && !c.locks.empty()) {
        std::string out;
        for (const auto &lock : c.locks) {
            out += lock.syllable;
            out += '\'';
        }
        out += c.raw.substr(c.unlocked());
        return out;
    }
    return c.caret && !c.caret->prefix.empty() ? c.raw : c.caret ? c.caret->original : c.raw;
}

bool vime::mixed_initials_lead(const vime_session *s) {
    if (!s || s->language != VIME_ZH) return false;
    uint32_t consumed = 0;
    const auto *lead = s->locate(0, consumed);
    return lead && consumed == s->composition.size() && lead->words == 1 &&
           (lead->flags & VIME_INITIALS) && !(lead->flags & VIME_SPELLING) &&
           mixed_initials(s->composition.raw, lead->reading);
}

bool vime::chinese_candidate_detail(const vime_session *s, uint32_t index, std::string &genuine, bool &is_sentence) {
    if (!s || !chinese_layout(s->language)) return false;
    uint32_t consumed = 0;
    const auto *path = s->locate(index, consumed);
    if (!path) return false;
    genuine = path->text;
    is_sentence = path->words > 1;
    return true;
}

std::string vime::chinese_character_readings(const vime_dictionary *dictionary) {
    if (!dictionary) return {};
    std::string out;
    for (char ch = 'a'; ch <= 'z'; ++ch) {
        dictionary->data->lookup(VIME_ZH, std::string_view(&ch, 1), false, true, [&](const Word &word) {
            if (utf8_codepoints(word.text) != 1 || word.reading.find(' ') != std::string_view::npos) return true;
            char buf[32];
            std::snprintf(buf, sizeof(buf), "%.4f", -double(word.cost) / 1000.0);
            out.append(word.text);
            out.push_back('\t');
            out.append(word.reading);
            out.push_back('\t');
            out.append(buf);
            out.push_back('\n');
            return true;
        });
    }
    return out;
}

std::string vime::convert_script(const vime_dictionary *dictionary, std::string_view text, uint32_t script) {
    if (!dictionary || text.empty() || script == VIME_ORIGINAL) return std::string(text);
    return convert(*dictionary->data, text, script);
}

vime_status vime::adjust_range(vime_session *s, int delta) {
    if (s->language != VIME_JA && s->language != VIME_ROMAJI) return VIME_UNSUPPORTED;
    const auto &c = s->composition;
    if (!delta || !c.japanese || !c.size()) return vime_set_range(s, 0);
    const auto &ends = c.japanese->ends;
    const auto at = s->range ? std::find(ends.begin(), ends.end(), s->range) - ends.begin()
                             : std::ptrdiff_t(c.size());
    auto target = std::clamp<int64_t>(int64_t(at) + delta, 1, c.size());
    if (!s->range && delta == -1 && !c.frames.back().paths.empty()) {
        // First contraction selects the leading word of the best lexical path.
        const auto &reading = c.frames.back().paths.front().reading;
        auto split = reading.find(' ');
        if (split != std::string::npos) {
            auto it = std::find_if(c.frames.begin() + 1, c.frames.end(), [&](const Frame &frame) {
                return frame.byte_end == split;
            });
            if (it != c.frames.end()) target = it - c.frames.begin();
        }
    }
    // Never cut a multi-kana romaji key sequence (kyo, nya, ...).
    while (target > 1 && !ends[target] && delta < 0) --target;
    while (!ends[target] && target < int64_t(c.size())) ++target;
    return vime_set_range(s, ends[target]);
}

std::string vime::kana_suffix(const vime_session *s, uint32_t consumed) {
    const auto &c = s->composition;
    if (!c.japanese || !consumed || consumed >= c.input_size()) return {};
    const auto &ends = c.japanese->ends;
    auto it = std::find(ends.begin(), ends.end(), consumed);
    return it == ends.end() ? std::string{} : c.japanese->display.substr(c.frames[it - ends.begin()].byte_end);
}

std::string vime::kana_range(const vime_session *s) {
    const auto &c = s->composition;
    if (!c.japanese || !c.size()) return {};
    auto suffix = kana_suffix(s, s->range);
    const auto &reading = c.japanese->display;
    return reading.substr(0, reading.size() - suffix.size()) + "｜" + suffix;
}

std::string vime::japanese_raw_keys(const vime_session *s) {
    if (!s || !s->composition.japanese || s->range) return {};
    return encode(s->composition.japanese->keys);
}

std::string vime::japanese_all_raw_keys(const vime_session *s) {
    if (!s || !s->composition.japanese) return {};
    return encode(s->composition.japanese->keys);
}

std::string vime::japanese_finalized_kana(const vime_session *s) {
    if (!s || !s->composition.japanese) return {};
    return encode(s->composition.japanese->kana);
}

uint32_t vime::japanese_input_keys(const vime_session *s) {
    if (!s || !s->composition.japanese) return 0;
    return uint32_t(s->composition.japanese->keys.size());
}

uint32_t vime::japanese_active_keys(const vime_session *s) {
    if (!s || !s->composition.japanese) return 0;
    return s->range ? s->range : uint32_t(s->composition.japanese->keys.size());
}

const JapaneseCorrectionMeta *vime::japanese_correction_meta(const vime_session *s, std::string_view reading) {
    if (!s || reading.empty()) return nullptr;
    for (const auto &meta : s->composition.ja_corr_meta)
        if (meta.reading == reading) return &meta;
    return nullptr;
}

vime_status vime::update_live_options(vime_session *s, uint32_t flags) {
    if (!s) return VIME_INVALID_ARGUMENT;
    s->composition.options = flags;
    return guarded([&]() -> vime_status {
        if (s->composition.japanese && !s->composition.caret) {
            auto status = s->composition.reshape(*s->dictionary, s->language,
                                                 std::u32string(s->composition.japanese->keys), s->store.get());
            if (status != VIME_OK) return status;
        }
        s->changed(s->range);
        return VIME_OK;
    });
}

bool vime::japanese_pending_n(const vime_session *s) {
    if (!s || !s->composition.japanese) return false;
    return s->composition.japanese->display != encode(s->composition.japanese->kana);
}

std::string vime::japanese_settled_live_prefix(const vime_session *s) {
    if (!s || !s->composition.japanese) return {};
    const auto &kana = s->composition.japanese->kana;
    size_t tail = 0;
    while (tail < kana.size() && tail < 2 && kana[kana.size() - 1 - tail] >= U'a' &&
           kana[kana.size() - 1 - tail] <= U'z')
        ++tail;
    if (!tail || tail == kana.size()) return {};
    const size_t settled = kana.size() - tail;
    if (settled >= s->composition.frames.size() || s->composition.frames[settled].paths.empty()) return {};
    return s->composition.frames[settled].paths.front().text +
           encode(std::u32string_view(kana).substr(settled));
}

std::string vime::session_raw_keys(const vime_session *s) {
    if (!s || !*vime_preedit(s)) return {};
    const auto &c = s->composition;
    if (c.hangul) {
        std::u32string strokes;
        strokes.reserve(c.hangul->strokes.size());
        for (const auto &stroke : c.hangul->strokes) strokes += stroke.key;
        return encode(strokes);
    }
    if (c.japanese) return encode(c.japanese->keys);
    if (s->language == VIME_NINE_KEY && !c.locks.empty()) {
        std::string out = c.fixed_keys;
        for (const auto &lock : c.locks) {
            out += lock.syllable;
            out += '\'';
        }
        out += c.raw.substr(c.unlocked());
        return out;
    }
    return c.fixed_keys + c.raw;
}

vime_status vime::backspace_nine_key_tail(vime_session *s) {
    if (!s || s->language != VIME_NINE_KEY) return VIME_UNSUPPORTED;
    auto &c = s->composition;
    if (c.locks.empty() || c.cursor() <= c.unlocked()) return VIME_OUT_OF_RANGE;
    return guarded([&]() -> vime_status {
        if (c.caret) return s->edit({}, true);
        c.frames.pop_back();
        c.raw.resize(c.frames.back().byte_end);
        if (c.locks.back().undo_at > c.size()) c.locks.back().undo_at = c.size();
        s->changed();
        return VIME_OK;
    });
}

std::vector<std::string> vime::exact_emoji(const vime_dictionary *dictionary, std::string_view key, size_t limit) {
    std::vector<std::string> out;
    if (!dictionary || key.empty() || !limit) return out;
    dictionary->data->lookup(emoji, key, false, false, [&](const Word &word) {
        if (std::find(out.begin(), out.end(), word.text) == out.end())
            out.emplace_back(word.text);
        return out.size() < limit;
    });
    return out;
}

void vime::set_personal_filter(vime_session *session, PersonalFilter filter) {
    if (!session) return;
    session->personal_filter = std::move(filter);
    session->changed(session->range);
}

extern "C" {
uint32_t vime_abi_version() { return VIME_ABI_VERSION; }

vime_status vime_dictionary_open(const uint8_t *bytes, size_t size, vime_dictionary **out) {
    if (!out) return VIME_INVALID_ARGUMENT;
    *out = nullptr;
    if (!bytes) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        auto dictionary = std::make_shared<vime::Dictionary>();
        if (!dictionary->load({bytes, size})) return VIME_BAD_DICTIONARY;
        *out = new vime_dictionary{std::move(dictionary)};
        return VIME_OK;
    });
}

vime_status vime_dictionary_map(const char *path, vime_dictionary **out) {
    return vime_dictionary_map_cached(path, nullptr, out);
}

vime_status vime_dictionary_map_cached(const char *path, const char *cache_directory, vime_dictionary **out) {
    if (!out) return VIME_INVALID_ARGUMENT;
    *out = nullptr;
    if (!path) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        auto dictionary = std::make_shared<vime::Dictionary>();
        if (!dictionary->map_file(path, cache_directory)) return VIME_BAD_DICTIONARY;
        *out = new vime_dictionary{std::move(dictionary)};
        return VIME_OK;
    });
}

vime_status vime_lookup(const vime_dictionary *dictionary, uint32_t language, const char *surface,
                        int32_t continuations, uint32_t limit, vime_word_callback callback, void *context) {
    if (!dictionary || !surface || !*surface || !callback || !language ||
        language >= std::size(vime::language_names) || !limit || limit > 256) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        const std::string_view query(surface);
        std::u32string decoded;
        if (query.size() > 255 || !decode(query, decoded)) return VIME_INVALID_INPUT;
        std::vector<Word> best;
        if (language == VIME_ROMAJI) language = VIME_JA;
        dictionary->data->lookup(language, query, true, continuations, [&](const Word &word) {
            if (continuations && word.text == query) return true;
            const auto pos = std::upper_bound(best.begin(), best.end(), word.cost,
                [](uint32_t cost, const Word &w) { return cost < w.cost; });
            if (pos != best.end() || best.size() < limit) {
                best.insert(pos, word);
                if (best.size() > limit) best.pop_back();
            }
            return true;
        });
        for (const Word &word : best) {
            const auto text = continuations ? word.text.substr(query.size()) : word.text;
            callback(context, std::string(text).c_str(), std::string(word.reading).c_str(), word.cost);
        }
        return VIME_OK;
    });
}

vime_status vime_emoji_search(const vime_dictionary *dictionary, const char *query, uint32_t limit,
                              vime_word_callback callback, void *context) {
    if (!dictionary || !query || !callback || !limit || limit > 256) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        KanaInput input;
        if (!*query || std::string_view(query).size() > max_input * 4 ||
            !decode(query, input.keys) || input.keys.size() > max_input) return VIME_INVALID_INPUT;
        std::erase(input.keys, U' ');
        if (input.keys.empty()) return VIME_INVALID_INPUT;
        for (auto &c : input.keys) if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
        const std::string ascii = encode(input.keys);
        std::vector<std::string> keys;
        if (transcribe(input, true) && input.display != ascii) keys.push_back(input.display);
        keys.push_back(ascii);
        std::vector<Word> best;
        const auto &data = *dictionary->data;
        // Finish exact matches (Hiragana before ASCII) before sorting prefix matches by cost.
        for (const auto &key : keys) {
            if (best.size() >= limit) break;
            data.lookup(emoji, key, false, false, [&](const Word &word) {
                if (std::none_of(best.begin(), best.end(), [&](const Word &w) { return w.text == word.text; }))
                    best.push_back(word);
                return best.size() < limit;
            });
        }
        if (best.size() < limit) {
            std::vector<Word> pool;
            for (const auto &key : keys) {
                data.lookup(emoji, key, false, true, [&](const Word &word) {
                    if (word.key != key) pool.push_back(word);
                    return pool.size() < 2048;
                });
            }
            std::stable_sort(pool.begin(), pool.end(), [](const Word &a, const Word &b) {
                return std::tuple{a.cost, a.key.size(), a.text} < std::tuple{b.cost, b.key.size(), b.text};
            });
            for (const auto &word : pool) {
                if (best.size() >= limit) break;
                if (std::none_of(best.begin(), best.end(), [&](const Word &w) { return w.text == word.text; }))
                    best.push_back(word);
            }
        }
        for (const auto &item : best)
            callback(context, std::string(item.text).c_str(), std::string(item.reading).c_str(), item.cost);
        return VIME_OK;
    });
}

vime_status vime_japanese_next(const vime_dictionary *dictionary, const char *preceding, uint32_t limit,
                               vime_word_callback callback, void *context) {
    if (!dictionary || !preceding || !callback || !limit || limit > 256) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        const std::string_view context_text(preceding);
        std::u32string chars;
        if (context_text.size() > max_input * 4 || !decode(context_text, chars) ||
            chars.size() > max_input) return VIME_INVALID_INPUT;
        const auto &data = *dictionary->data;
        uint32_t previous = 0;
        for (size_t n = std::min(chars.size(), max_reading); n; --n) {
            auto ending = encode(std::u32string_view(chars).substr(chars.size() - n));
            bool found = false;
            data.lookup(VIME_JA, ending, true, false, [&](const Word &w) {
                previous = w.right();
                found = true;
                return false;
            });
            if (found) break;
        }
        std::vector<Word> pool;
        data.lookup(ja_next, "next", false, false, [&](Word w) {
            w.cost += data.transition(previous, w.left());
            if (!context_text.ends_with(w.text)) pool.push_back(w);
            return true;
        });
        std::sort(pool.begin(), pool.end(), [](const Word &a, const Word &b) {
            return std::tie(a.cost, a.text, a.reading) < std::tie(b.cost, b.text, b.reading);
        });
        std::vector<Word> best;
        for (const auto &word : pool) {
            if (std::none_of(best.begin(), best.end(), [&](const Word &w) { return w.text == word.text; }))
                best.push_back(word);
            if (best.size() == limit) break;
        }
        for (const auto &item : best)
            callback(context, std::string(item.text).c_str(), std::string(item.reading).c_str(), item.cost);
        return VIME_OK;
    });
}

vime_status vime_japanese_extend(const vime_dictionary *dictionary, const char *preceding, uint32_t limit,
                                 vime_word_callback callback, void *context) {
    if (!dictionary || !preceding || !callback || !limit || limit > 256) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        const std::string_view context_text(preceding);
        std::u32string chars;
        if (context_text.size() > max_input * 4 || !decode(context_text, chars) ||
            chars.size() > max_input) return VIME_INVALID_INPUT;
        const auto &data = *dictionary->data;
        // The right grammar class of the word that ends at `end` characters.
        auto right_class = [&](size_t end) {
            for (size_t n = std::min(end, max_reading); n; --n) {
                uint32_t found = 0;
                bool any = false;
                data.lookup(VIME_JA, encode(std::u32string_view(chars).substr(end - n, n)), true, false,
                            [&](const Word &w) { found = w.right(); any = true; return false; });
                if (any) return found;
            }
            return uint32_t(0);
        };
        struct Found { std::string text, tail; uint32_t cost; };
        std::vector<Found> pool;
        // Tails of up to eight characters that are words themselves, longest
        // first; a single character would extend almost anything.
        for (size_t n = std::min<size_t>(chars.size(), 8); n >= 2; --n) {
            const auto tail = encode(std::u32string_view(chars).substr(chars.size() - n));
            bool word = false;
            data.lookup(VIME_JA, tail, true, false, [&](const Word &) { word = true; return false; });
            if (!word) continue;
            const uint32_t previous = right_class(chars.size() - n);
            size_t seen = 0;
            data.lookup(VIME_JA, tail, true, true, [&](const Word &w) {
                if (++seen > 4096) return false;
                if (w.text.size() > tail.size() && w.text.size() <= tail.size() + 4 * 8)
                    pool.push_back({std::string(w.text), tail, w.cost + data.transition(previous, w.left())});
                return true;
            });
        }
        std::stable_sort(pool.begin(), pool.end(), [](const Found &a, const Found &b) {
            return std::tie(a.cost, a.text) < std::tie(b.cost, b.text);
        });
        std::vector<const Found *> best;
        for (const auto &item : pool) {
            if (std::none_of(best.begin(), best.end(), [&](const Found *f) { return f->text == item.text; }))
                best.push_back(&item);
            if (best.size() == limit) break;
        }
        for (const auto *item : best) callback(context, item->text.c_str(), item->tail.c_str(), item->cost);
        return VIME_OK;
    });
}

void vime_dictionary_close(vime_dictionary *dictionary) { delete dictionary; }

vime_status vime_session_create(const vime_dictionary *dictionary, uint32_t language,
                                vime_session **out) {
    if (!out) return VIME_INVALID_ARGUMENT;
    *out = nullptr;
    if (!dictionary || !language || (language > VIME_JYUTPING && language != VIME_ROMAJI &&
        language != VIME_KOREAN && language != VIME_CHEONJIIN && language != VIME_ENGLISH)) return VIME_INVALID_ARGUMENT;
    return guarded([&] {
        auto session = std::make_unique<vime_session>();
        session->dictionary = dictionary->data;
        session->language = language;
        *out = session.release();
        return VIME_OK;
    });
}

void vime_session_destroy(vime_session *session) { delete session; }

vime_status vime_store_open(const char *path, vime_store **out) {
    if (!out) return VIME_INVALID_ARGUMENT;
    *out = nullptr;
    if (path && !*path) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        auto store = std::make_unique<vime_store>();
        store->data = std::make_shared<Personal>(path ? path : "");
        const auto status = store->data->open();
        if (status == VIME_OK) *out = store.release();
        return status;
    });
}

void vime_store_close(vime_store *store) { delete store; }

vime_status vime_store_apply(vime_store *store, const vime_user_event *events, uint32_t count, uint32_t *applied) {
    if (applied) *applied = 0;
    if (!store || !events || !count || !applied || count > 100000) return VIME_INVALID_ARGUMENT;
    return guarded([&] { return store->data->apply({events, count}, *applied); });
}

vime_status vime_store_clear_learning(vime_store *store, uint64_t event_id) {
    if (!store || !event_id) return VIME_INVALID_ARGUMENT;
    uint32_t count;
    return guarded([&] { return store->data->apply({}, count, event_id); });
}

vime_status vime_session_set_store(vime_session *s, const vime_store *store) {
    if (!s) return VIME_INVALID_ARGUMENT;
    if (!store || s->store != store->data) s->composition.held_word.reset();
    s->store = store ? store->data : nullptr;
    s->changed(s->range);
    return VIME_OK;
}

vime_status vime_acknowledge(vime_session *s, uint64_t revision, uint64_t event_id) {
    if (!s || !event_id) return VIME_INVALID_ARGUMENT;
    if (!s->store) return VIME_UNSUPPORTED;
    if (!s->receipt || s->receipt->selected_revision != revision || s->receipt->acknowledgement)
        return VIME_STALE;
    if (!s->receipt->selection) return VIME_UNSUPPORTED;
    const auto &key = *s->receipt->selection;
    const vime_user_event event{event_id, key.language, VIME_LEARNED, key.keys.c_str(),
                                key.reading.c_str(), key.text.c_str(), 1};
    return guarded([&]() -> vime_status {
        uint32_t count = 0;
        auto status = s->store->apply({&event, 1}, count);
        if (status != VIME_OK) return status;
        if (!count) return VIME_STALE;
        s->receipt->acknowledgement = event_id;
        return VIME_OK;
    });
}

vime_status vime_set_shuangpin(vime_session *s, const char *scheme) {
    if (!s || !scheme || !s->composition.display().empty()) return VIME_INVALID_ARGUMENT;
    if (s->language != VIME_SHUANGPIN) return VIME_UNSUPPORTED;
    return guarded([&]() -> vime_status {
        auto view = std::make_shared<vime::Dictionary>(*s->dictionary);
        if (!view->select_scheme(scheme)) return VIME_UNSUPPORTED;
        s->dictionary = std::move(view);
        s->changed();
        return VIME_OK;
    });
}

vime_status vime_set_options(vime_session *s, uint32_t flags) {
    if (!s || !s->composition.display().empty()) return VIME_INVALID_ARGUMENT;
    if (s->language == VIME_NINE_KEY) {
        if (flags & ~(VIME_DISPLAY_READING | VIME_HOLD_PREFIX | VIME_INITIALS))
            return VIME_INVALID_ARGUMENT;
    } else if (s->language == VIME_JYUTPING) {
        if (flags & ~(VIME_DISPLAY_READING | VIME_HOLD_PREFIX))
            return VIME_INVALID_ARGUMENT;
    } else if (s->language == VIME_SHUANGPIN) {
        if (flags & ~(VIME_DISPLAY_READING | VIME_HOLD_PREFIX | VIME_INITIALS | VIME_MIXED_ENGLISH))
            return VIME_INVALID_ARGUMENT;
    } else if (s->language == VIME_BOPOMOFO) {
        if (flags & ~(VIME_HOLD_PREFIX | VIME_INITIALS)) return VIME_INVALID_ARGUMENT;
    } else if (s->language == VIME_ZH) {
        if (flags & ~(VIME_SPELLING | VIME_MIXED_ENGLISH | VIME_INITIALS | fuzzy_mask | VIME_HOLD_PREFIX))
            return VIME_INVALID_ARGUMENT;
    } else if (chinese_layout(s->language)) {
        if (flags & ~VIME_HOLD_PREFIX) return VIME_INVALID_ARGUMENT;
    } else if (s->language == VIME_KOREAN) {
        if (flags & ~VIME_KOREAN_ONLY) return VIME_INVALID_ARGUMENT;
    } else if (s->language == VIME_ROMAJI) {
        if (flags & ~(VIME_MIXED_ENGLISH | VIME_PINYIN_KANJI)) return VIME_INVALID_ARGUMENT;
    } else return VIME_INVALID_ARGUMENT;
    s->composition.options = flags;
    s->changed();
    return VIME_OK;
}

vime_status vime_set_date(vime_session *s, uint32_t date) {
    if (!s || (s->language != VIME_JA && s->language != VIME_ROMAJI) ||
        s->composition.size() || (date && !valid_date(date))) return VIME_INVALID_ARGUMENT;
    s->composition.date = date;
    s->changed();
    return VIME_OK;
}

const char *vime_live_preedit(const vime_session *s) {
    if (!s || !s->composition.japanese || s->composition.caret || s->range) return vime_preedit(s);
    constexpr uint32_t non_live = VIME_COMPLETION | VIME_SPELLING | VIME_CALENDAR |
                                  VIME_LITERAL | VIME_PARTICLE | VIME_MIXED_ENGLISH;
    const uint32_t total = uint32_t(s->composition.input_size());
    if (!s->personalized.empty() && s->personalized_keys == total &&
        !(s->personalized.front().flags & non_live))
        return s->personalized.front().text.c_str();
    for (const auto &choice : s->composition.choices) {
        if (!(choice.flags & non_live)) return s->render(choice).c_str();
    }
    return vime_preedit(s);
}

vime_status vime_set_script(vime_session *s, uint32_t script) {
    if (!s || !chinese_layout(s->language) || script > VIME_HONG_KONG) return VIME_INVALID_ARGUMENT;
    if (s->script != script) {
        s->script = script;
        for (auto &frame : s->composition.frames)
            for (auto &path : frame.paths) path.display.clear();
        s->changed(s->range);
    }
    return VIME_OK;
}

vime_status vime_reconvert(vime_session *s, const char *surface) {
    if (!s || !surface || s->composition.size()) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        std::u32string decoded;
        if (std::string_view(surface).size() > 4 * max_input || !decode(surface, decoded) || decoded.size() > 30)
            return VIME_INVALID_INPUT;
        auto keys = retype(*s->dictionary, s->language == VIME_ROMAJI ? uint32_t(VIME_JA) : s->language, surface);
        if (keys.empty() && chinese_layout(s->language)) {
            for (auto script : {VIME_SIMPLIFIED, VIME_TRADITIONAL}) {
                const auto normalized = convert(*s->dictionary, surface, script);
                keys = retype(*s->dictionary, s->language, normalized);
                if (!keys.empty()) break;
            }
        }
        if (keys.empty()) return VIME_INVALID_INPUT;
        if (s->language == VIME_ZH) {
            // Keep the syllables the word was read with where the letters
            // alone read otherwise: 西安 returns xi'an, not xian (先).
            std::string reading = retype(*s->dictionary, VIME_ZH, surface, true);
            std::string separated;
            bool start = true;
            for (char c : reading) {
                if (c == ' ') { start = true; continue; }
                if (start && !separated.empty() && (c == 'a' || c == 'e' || c == 'o')) separated += '\'';
                separated += c;
                start = false;
            }
            std::string letters = separated;
            std::erase(letters, '\'');
            if (letters == keys) keys = std::move(separated);
        }
        return vime_type(s, keys.data(), keys.size());
    });
}

vime_status vime_restore(vime_session *s, uint64_t revision, const char *inserted) {
    if (!s || !inserted) return VIME_INVALID_ARGUMENT;
    if (!s->receipt || revision != s->receipt->selected_revision || s->commit != inserted)
        return VIME_STALE;
    return guarded([&]() -> vime_status {
        std::optional<vime_session::DirectEdit> edit;
        if (s->receipt->before.english)
            edit.emplace(vime_session::DirectEdit{s->commit, s->receipt->before.english->prefix});
        if (s->receipt->acknowledgement) {
            uint32_t changes;
            auto status = s->store->apply({}, changes, 0, s->receipt->acknowledgement);
            if (status != VIME_OK) return status;
        }
        s->composition = std::move(s->receipt->before);
        s->changed(s->receipt->selected_range);
        s->direct = std::move(edit);
        return VIME_OK;
    });
}

void vime_reset(vime_session *session) {
    if (!session) return;
    session->composition.caret.reset();
    session->composition.prefix_frames.clear();
    session->composition.fixed_keys.clear();
    session->composition.held_word.reset();
    session->composition.english.reset();
    session->composition.hangul.reset();
    session->composition.japanese.reset();
    session->composition.choices.clear();
    session->composition.scoped_choices.clear();
    session->composition.jpinyin_prefix_paths.clear();
    session->composition.jpinyin_prefix_consumed = 0;
    session->composition.ja_corr_meta.clear();
    session->composition.pinyin_context = false;
    session->composition.frames.resize(1);
    session->composition.raw.clear();
    session->composition.locked.clear();
    session->composition.locks.clear();
    session->commit.clear();
    session->changed();
}

const char *vime_preedit(const vime_session *session) {
    return session ? session->composition.display().c_str() : nullptr;
}

uint32_t vime_syllable_breaks(const vime_session *session, uint32_t *offsets, uint32_t capacity) {
    if (!session || (session->language != VIME_ZH && session->language != VIME_BOPOMOFO)) return 0;
    const auto &c = session->composition;
    const auto &shown = c.display();
    if (c.hangul || c.japanese || !c.size() || !shown.ends_with(c.raw)) return 0;
    const uint32_t base = utf16_length(shown) - utf16_length(c.raw);
    size_t end = c.size();
    while (end && c.frames[end].paths.empty()) --end;
    if (session->language == VIME_BOPOMOFO) {
        uint32_t count = 0;
        size_t pos = 0;
        uint32_t u16 = 0;
        auto emit_gap = [&](uint32_t at) {
            if (offsets && count < capacity) offsets[count] = at;
            ++count;
        };
        auto advance_frame = [&]() {
            const auto piece = std::string_view(c.raw).substr(
                c.frames[pos].byte_end, c.frames[pos + 1].byte_end - c.frames[pos].byte_end);
            u16 += utf16_length(piece);
            ++pos;
        };
        if (end) {
            const auto &best = c.frames[end].paths.front();
            while (pos < c.size() && c.frames[pos + 1].separator) advance_frame();
            for (uint8_t width : best.widths) {
                for (uint8_t k = 0; k < width && pos < c.size(); ++k) {
                    while (pos < c.size() && c.frames[pos + 1].separator) advance_frame();
                    if (pos < c.size()) advance_frame();
                }
                while (pos < c.size() && c.frames[pos + 1].separator) advance_frame();
                if (pos < c.size()) emit_gap(base + u16);
            }
        }
        while (pos < c.size()) {
            const bool sep = c.frames[pos + 1].separator;
            advance_frame();
            if (sep && pos < c.size()) emit_gap(base + u16);
        }
        return std::min(count, capacity);
    }
    if (!end) return 0;
    // A reading that does not line up (fuzzy, a correction) leaves the
    // letters together rather than split them wrongly.
    const std::string_view raw = c.raw;
    const auto typed = raw.substr(0, c.frames[end].byte_end);
    std::string_view reading = c.frames[end].paths.front().reading;
    if (end == c.size() && (c.options & (VIME_INITIALS | VIME_SPELLING))) {
        if (const auto &comp = session->completions(end); !comp.empty())
            reading = comp.front().reading;
    }
    // A reading that cuts a syllable short inside (go n for gon read as guo
    // ni) gives way to the syllables the letters themselves spell.
    bool cut = false;
    auto ends = lay_reading(typed, reading, &cut);
    if (ends.empty() || cut) {
        if (auto own = pinyin_pieces(typed); !own.empty()) ends = std::move(own);
    }
    if (ends.empty() && typed.find('\'') == typed.npos) {
        // Align reading syllables against typed letters (handles both
        // same-length typos and length-changing typos like zhngguo / mingtiian).
        std::vector<std::string_view> targets;
        for (size_t from = 0; from < reading.size();) {
            auto space = reading.find(' ', from);
            targets.push_back(reading.substr(from, space - from));
            if (space == reading.npos) break;
            from = space + 1;
        }
        const size_t M = targets.size(), N = typed.size();
        const bool ascii_targets = !targets.empty() && std::all_of(targets.begin(), targets.end(), [](std::string_view t) {
            return !t.empty() && t.find_first_not_of("abcdefghijklmnopqrstuvwxyz") == t.npos;
        });
        if (ascii_targets && N >= M && N <= 64 && M <= 24) {
            auto align_cost = [](std::string_view a, std::string_view b) -> uint32_t {
                if (a == b || canonical_mandarin_syllable(a) == b) return 0;
                const size_t al = a.size(), bl = b.size();
                uint32_t d[16][16]{};
                if (al >= 15 || bl >= 15) return 1000u;
                for (size_t x = 0; x <= al; ++x) d[x][0] = uint32_t(x * 2);
                for (size_t y = 0; y <= bl; ++y) d[0][y] = uint32_t(y * 2);
                for (size_t x = 1; x <= al; ++x) {
                    for (size_t y = 1; y <= bl; ++y) {
                        const uint32_t sub = (a[x - 1] == b[y - 1]) ? 0u : 2u;
                        uint32_t best = std::min({d[x - 1][y] + 2u, d[x][y - 1] + 2u, d[x - 1][y - 1] + sub});
                        if (x >= 2 && y >= 2 && a[x - 1] == b[y - 2] && a[x - 2] == b[y - 1])
                            best = std::min(best, d[x - 2][y - 2] + 2u);
                        d[x][y] = best;
                    }
                }
                uint32_t dist = d[al][bl];
                if (a[0] != b[0]) ++dist;
                return dist;
            };
            constexpr uint32_t inf = 1'000'000u;
            std::vector<uint32_t> dp((M + 1) * (N + 1), inf);
            std::vector<size_t> back((M + 1) * (N + 1), 0);
            dp[0] = 0;
            for (size_t s = 0; s < M; ++s) {
                const size_t max_piece = std::max<size_t>(7, targets[s].size() + 2);
                for (size_t p = s; p < N; ++p) {
                    const uint32_t cur = dp[s * (N + 1) + p];
                    if (cur >= inf) continue;
                    for (size_t len = 1; len <= max_piece && p + len <= N; ++len) {
                        const uint32_t edge = align_cost(typed.substr(p, len), targets[s]);
                        if (s + 1 < M && edge > 6u) continue;
                        if (edge >= 1000u) continue;
                        const size_t next = (s + 1) * (N + 1) + (p + len);
                        if (cur + edge < dp[next]) {
                            dp[next] = cur + edge;
                            back[next] = p;
                        }
                    }
                }
            }
            if (dp[M * (N + 1) + N] <= uint32_t(M * 6)) {
                ends.resize(M);
                size_t cur_p = N;
                for (size_t s = M; s-- > 0;) {
                    ends[s] = cur_p;
                    cur_p = back[(s + 1) * (N + 1) + cur_p];
                }
            }
        }
    }
    if (ends.empty()) return 0;
    if (ends.back() < raw.size()) ends.push_back(raw.size());
    // Initials read as words of their own stay with what follows when
    // together they start a syllable: zh, not z h; be, not b e.
    std::vector<size_t> kept;
    for (size_t i = 0; i + 1 < ends.size(); ++i) {
        size_t from = kept.empty() ? 0 : kept.back();
        auto piece = raw.substr(from, ends[i] - from);
        auto joined = raw.substr(from, ends[i + 1] - from);
        const bool consonants = piece.find_first_of("aeiouv") == piece.npos;
        if (consonants && joined.find('\'') == joined.npos && pinyin_openings().contains(std::string(joined)))
            continue;
        kept.push_back(ends[i]);
    }
    uint32_t count = 0;
    for (auto at : kept) {
        if (at >= raw.size() || raw[at] == '\'' || (at && raw[at - 1] == '\'')) continue;
        if (offsets && count < capacity) offsets[count] = base + uint32_t(at);
        ++count;
    }
    return std::min(count, capacity);
}

const char *vime_chinese_keys(const vime_session *session) {
    if (!session || !chinese_layout(session->language)) return nullptr;
    const auto &buffer = session->composition;
    return (buffer.caret ? buffer.caret->original : buffer.raw).c_str();
}

uint32_t vime_caret(const vime_session *session) {
    if (!session) return 0;
    const auto &buffer = session->composition;
    return buffer.caret ? buffer.caret->offset : utf16_length(buffer.display());
}

vime_status vime_set_caret(vime_session *session, uint32_t offset) {
    if (!session) return VIME_INVALID_ARGUMENT;
    if (!chinese_layout(session->language)) return VIME_UNSUPPORTED;
    return guarded([&]() -> vime_status {
        auto &buffer = session->composition;
        if (!buffer.caret && offset >= utf16_length(buffer.display())) return VIME_OK;
        std::optional<Caret> initial;
        if (!buffer.caret)
            initial.emplace(buffer.layout(*session->dictionary, session->language, buffer.size(), {}));
        auto &caret = initial ? *initial : *buffer.caret;
        const auto index = caret.nearest(offset);
        if (offset == caret.offset && index == caret.index) return VIME_OK;
        buffer.prepare_prefix(*session->dictionary, session->language, index);
        caret.index = index;
        caret.offset = offset;
        if (initial) buffer.caret.emplace(std::move(*initial));
        session->changed(session->range);
        return VIME_OK;
    });
}

vime_status vime_type(vime_session *session, const char *keys, size_t length) {
    if (!session || !keys) return VIME_INVALID_ARGUMENT;
    return guarded([&] {
        if (session->language == VIME_ENGLISH) return session->english_input({keys, length}, false);
        if (session->composition.caret || (session->composition.options & VIME_DISPLAY_READING))
            return session->edit({keys, length}, false);
        auto status = session->composition.append(*session->dictionary, session->language, {keys, length},
                                                  100, false, session->store.get());
        if (status == VIME_OK) session->changed();
        return status;
    });
}

const char *vime_direct_prefix(const vime_session *session) {
    if (!session || session->language != VIME_ENGLISH) return nullptr;
    const auto &english = session->composition.english;
    return english ? english->prefix.c_str() : "";
}

vime_status vime_take_edit(vime_session *session, vime_edit *out) {
    if (!session || !out) return VIME_INVALID_ARGUMENT;
    *out = {};
    if (!session->direct || !session->direct->ready) return VIME_STALE;
    auto &edit = *session->direct;
    *out = {edit.replace.c_str(), edit.insert.c_str(), session->revision};
    edit.ready = false;
    return VIME_OK;
}

vime_status vime_touch(vime_session *s, vime_point point, const vime_point *centres) {
    if (!s || s->language != VIME_ENGLISH) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        auto state = s->composition.english.value_or(English{});
        char key = state.touch(*s->dictionary, point, centres);
        if (!key) return VIME_INVALID_INPUT;
        return s->english_input({&key, 1}, false);
    });
}

vime_status vime_glide(vime_session *s, const vime_point *points, size_t count, const vime_point *centres) {
    if (!s || !points || s->language != VIME_ENGLISH) return VIME_INVALID_ARGUMENT;
    if (count < 2 || count > 2048) return VIME_INVALID_INPUT;
    return guarded([&]() -> vime_status {
        auto candidates = glide(*s->dictionary, {points, count}, centres);
        if (candidates.empty()) return VIME_INVALID_INPUT;
        s->composition.update_english({}, std::move(candidates));
        s->changed();
        return VIME_OK;
    });
}

vime_status vime_tap(vime_session *session, const char *key, uint32_t elapsed_ms) {
    if (!session || !key || session->language != VIME_CHEONJIIN) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        std::u32string decoded;
        if (!decode(key, decoded) || decoded.size() != 1) return VIME_INVALID_INPUT;
        auto status = session->composition.append(*session->dictionary, session->language, key, elapsed_ms);
        if (status == VIME_OK) session->changed();
        return status;
    });
}

vime_status vime_backspace(vime_session *session) {
    if (!session) return VIME_INVALID_ARGUMENT;
    auto &buffer = session->composition;
    if (session->language == VIME_ENGLISH)
        return guarded([&] { return session->english_input({}, true); });
    if (!buffer.size() && buffer.caret && !buffer.caret->prefix.empty() && !buffer.fixed_keys.empty()) {
        return guarded([&]() -> vime_status {
            std::u32string fx_scalars;
            if (!decode(buffer.fixed_keys, fx_scalars)) return VIME_INVALID_INPUT;
            Composition next;
            next.options = buffer.options;
            next.date = buffer.date;
            if (!buffer.fixed_keys.empty()) {
                auto status = next.append(*session->dictionary, session->language, buffer.fixed_keys);
                if (status != VIME_OK) return status;
            }
            if (next.options & VIME_DISPLAY_READING)
                next.map_caret(*session->dictionary, session->language, next.size(), {});
            buffer = std::move(next);
            session->changed();
            return VIME_OK;
        });
    }
    if (!buffer.size()) return VIME_OUT_OF_RANGE;
    if (buffer.hangul) return guarded([&]() -> vime_status {
        auto next = *buffer.hangul;
        next.erase(session->language == VIME_CHEONJIIN);
        buffer.update_korean(*session->dictionary, std::move(next), session->language == VIME_CHEONJIIN);
        session->changed();
        return VIME_OK;
    });
    if (buffer.japanese && !buffer.caret) return guarded([&] {
        auto keys = backspace_keys(*buffer.japanese, session->language == VIME_ROMAJI);
        auto status = buffer.reshape(*session->dictionary, session->language, std::move(keys), session->store.get());
        if (status == VIME_OK) session->changed();
        return status;
    });
    if (!buffer.locks.empty() && buffer.cursor() == buffer.locks.back().undo_at)
        return guarded([&] { return session->lock({}, buffer.locks.size() - 1); });
    if (buffer.caret) return guarded([&] { return session->edit({}, true); });
    buffer.frames.pop_back();
    buffer.raw.resize(buffer.frames.back().byte_end);
    session->changed();
    return VIME_OK;
}

vime_status vime_set_range(vime_session *session, uint32_t count) {
    if (!session) return VIME_INVALID_ARGUMENT;
    if (count > session->composition.input_size()) return VIME_OUT_OF_RANGE;
    if (count && session->composition.hangul && count != session->composition.size())
        return VIME_OUT_OF_RANGE;
    auto &c = session->composition;
    if (c.japanese && count == c.input_size()) count = 0;
    if (count == session->range) return VIME_OK;
    if (c.japanese && count && count < c.input_size()) {
        const auto &ends = c.japanese->ends;
        auto it = std::find(ends.begin(), ends.end(), count);
        if (it == ends.end()) return VIME_OUT_OF_RANGE;
        return guarded([&]() -> vime_status {
            c.scoped_choices = c.japanese_choices(*session->dictionary, *c.japanese, size_t(it - ends.begin()));
            session->changed(count);
            return VIME_OK;
        });
    }
    c.scoped_choices.clear();
    session->changed(count);
    return VIME_OK;
}

vime_status vime_syllables(const vime_session *session, vime_word_callback callback, void *context) {
    if (!session || !callback) return VIME_INVALID_ARGUMENT;
    return guarded([&] {
        for (const auto &value : session->syllables(session->composition.unlocked())) callback(context, value.c_str(), value.c_str(), 0);
        return VIME_OK;
    });
}

vime_status vime_lock_syllable(vime_session *session, const char *reading) {
    if (!session || !reading || !*reading) return VIME_INVALID_ARGUMENT;
    return guarded([&] { return session->lock(reading); });
}

vime_status vime_lock_next(vime_session *session, const char *reading) {
    if (!session || !reading || !*reading) return VIME_INVALID_ARGUMENT;
    return guarded([&] { return session->lock(reading, session->composition.locks.size()); });
}

const char *vime_locked_syllable(const vime_session *session) {
    if (!session || session->composition.locked.empty()) return nullptr;
    return session->composition.locked.c_str();
}

vime_status vime_rank_begin(vime_session *s, uint32_t limit, uint32_t budget_us, vime_rank_batch *batch) {
    if (!s || !batch || limit < 2 || limit > 32 || !budget_us) return VIME_INVALID_ARGUMENT;
    *batch = {};
    if (s->ranking.frozen || s->ranking.count) return VIME_STALE;
    if (s->composition.cursor() != s->composition.input_size()) return VIME_UNSUPPORTED;
    s->visit([&](const auto &paths, uint32_t keys) {
        if (paths.empty()) return false;
        if (s->composition.japanese && keys < s->composition.input_size()) return true;
        if (paths.size() >= 2)
            *batch = {s->revision, std::min(limit, uint32_t(paths.size())), keys};
        return true;
    });
    if (!batch->count) return VIME_OUT_OF_RANGE;
    s->ranking.count = batch->count;
    s->ranking.deadline = vime_session::Ranking::Clock::now() + std::chrono::microseconds(budget_us);
    return VIME_OK;
}

void vime_rank_freeze(vime_session *s) {
    if (s) s->ranking.frozen = true;
}

vime_status vime_rank_finish(vime_session *s, uint64_t revision, const int32_t *adjustments, uint32_t count) {
    if (!s || !adjustments || !count) return VIME_INVALID_ARGUMENT;
    auto &rank = s->ranking;
    if (revision != s->revision || rank.frozen || !rank.count) return VIME_STALE;
    if (count != rank.count) return VIME_INVALID_ARGUMENT;
    rank.frozen = true;
    using Clock = vime_session::Ranking::Clock;
    if (Clock::now() >= rank.deadline) return VIME_STALE;
    return guarded([&]() -> vime_status {
        std::vector<Path> ordered;
        uint32_t consumed = 0;
        s->visit([&](const auto &paths, uint32_t n) {
            if (paths.empty()) return false;
            ordered.assign(paths.begin(), paths.end());
            consumed = n;
            return true;
        });
        if (ordered.size() < count) return VIME_STALE;
        const uint32_t pinned = VIME_CALENDAR | VIME_REGISTERED | VIME_SHORTCUT | VIME_LEARNED | VIME_LITERAL |
                                (chinese_layout(s->language) ? uint32_t(VIME_MIXED_ENGLISH) : 0u);
        std::vector<Path> movable;
        movable.reserve(count);
        for (uint32_t i = 0; i < count; ++i) {
            if (ordered[i].flags & pinned) continue;
            auto item = ordered[i];
            item.cost = uint32_t(std::clamp<int64_t>(int64_t(item.cost) + adjustments[i], 0, UINT32_MAX));
            movable.push_back(std::move(item));
        }
        std::stable_sort(movable.begin(), movable.end(),
                         [](const Path &a, const Path &b) { return a.cost < b.cost; });
        size_t cursor = 0;
        for (uint32_t i = 0; i < count; ++i) {
            if (ordered[i].flags & pinned) continue;
            ordered[i] = std::move(movable[cursor++]);
        }
        if (Clock::now() >= rank.deadline) return VIME_STALE;
        // Replace only the first group. Preserve any pending direct edit
        // and undo receipt, which belong to the input transaction.
        s->personalized = std::move(ordered);
        s->personalized_keys = consumed;
        s->revision = next_revision.fetch_add(1);
        return VIME_OK;
    });
}

void vime_trim(vime_session *s) {
    if (!s) return;
    vime_rank_freeze(s);
    // Discard storage only where no borrowed text or key mapping can live.
    if (s->personalized.empty()) std::vector<Path>().swap(s->personalized);
    auto &buffer = s->composition;
    if (buffer.prefix_frames.empty()) std::vector<Frame>().swap(buffer.prefix_frames);
    if (buffer.choices.empty()) std::vector<Path>().swap(buffer.choices);
    if (buffer.scoped_choices.empty()) std::vector<Path>().swap(buffer.scoped_choices);
    if (buffer.jpinyin_prefix_paths.empty()) std::vector<Path>().swap(buffer.jpinyin_prefix_paths);
    if (buffer.locks.empty()) std::vector<Composition::Lock>().swap(buffer.locks);
    if (!buffer.size() && !buffer.caret && !buffer.japanese && !buffer.english && !buffer.hangul)
        guarded([&] {
            Composition fresh;
            fresh.options = buffer.options;
            fresh.date = buffer.date;
            buffer = std::move(fresh);
            return VIME_OK;
        });
}

uint32_t vime_candidate_count(const vime_session *session) {
    if (!session) return 0;
    uint32_t count = 0;
    session->visit([&](const auto &paths, uint32_t) {
        count += uint32_t(paths.size());
        return false;
    });
    return count;
}

uint32_t vime_candidate_flags(const vime_session *s, uint64_t revision, uint32_t index) {
    if (!s || s->revision != revision) return 0;
    uint32_t consumed;
    const auto *path = s->locate(index, consumed);
    return path ? path->flags : 0;
}

vime_status vime_candidate_at(const vime_session *session, uint32_t index, vime_candidate *out) {
    if (!out || !session) return VIME_INVALID_ARGUMENT;
    uint32_t consumed;
    const auto *path = session->locate(index, consumed);
    if (!path) return VIME_OUT_OF_RANGE;
    return guarded([&] {
        *out = {session->render(*path).c_str(), path->reading.c_str(), consumed,
                path->cost, session->revision, index};
        return VIME_OK;
    });
}

vime_status vime_select(vime_session *session, uint64_t revision, uint32_t index,
                        const char **commit) {
    if (!commit) return VIME_INVALID_ARGUMENT;
    *commit = nullptr;
    if (!session) return VIME_INVALID_ARGUMENT;
    if (session->revision != revision) return VIME_STALE;
    uint32_t consumed;
    const auto *path = session->locate(index, consumed);
    if (!path) return VIME_OUT_OF_RANGE;
    return guarded([&]() -> vime_status {
        const auto &old = session->composition;
        const auto remaining = old.suffix(consumed);
        Composition next;
        next.options = old.options;
        next.date = old.date;
        next.pinyin_context = old.pinyin_context || (old.japanese && (path->flags & VIME_PINYIN_KANJI));
        if (!remaining.empty()) {
            for (auto lock : old.locks) {
                if (lock.begin < consumed) continue;
                lock.begin -= consumed;
                lock.end -= consumed;
                lock.undo_at -= consumed;
                next.constrain(std::move(lock));
            }
            auto status = next.append(*session->dictionary, session->language, remaining, 100,
                                      old.caret.has_value(), session->store.get());
            if (status != VIME_OK) return status;
        }
        auto text = session->render(*path);
        if (old.size() && (old.caret || (old.options & VIME_HOLD_PREFIX))) {
            if (old.caret) text.insert(0, old.caret->prefix);
            if (!remaining.empty() && ((old.options & VIME_HOLD_PREFIX) || old.cursor() < old.size() ||
                                       (old.caret && !old.caret->prefix.empty()))) {
                next.fixed_keys = old.fixed_keys + old.raw.substr(0, old.frames[consumed].byte_end);
                next.map_caret(*session->dictionary, session->language, next.size(), std::move(text));
                text.clear();
            } else if (!remaining.empty() && (next.options & VIME_DISPLAY_READING)) {
                next.map_caret(*session->dictionary, session->language, next.size(), {});
            }
        }
        std::optional<vime_session::DirectEdit> edit;
        if (old.english) edit.emplace(vime_session::DirectEdit{old.english->prefix, text});
        std::optional<PersonalKey> selection;
        const bool has_prefix = old.caret && !old.caret->prefix.empty();
        const bool ja_ineligible = old.japanese &&
            ((path->flags & (VIME_LITERAL | VIME_COMPLETION | VIME_MIXED_ENGLISH)) ||
             ((path->flags & VIME_SPELLING) && path->text == path->reading));
        if (session->store && consumed && !ja_ineligible &&
            !(old.hangul && (path->flags & VIME_MIXED_ENGLISH)) &&
            !(path->flags & (VIME_CALENDAR | VIME_SHORTCUT | VIME_PINYIN_KANJI)) &&
            (!(path->flags & VIME_REGISTERED) || old.japanese) &&
            (!has_prefix || old.held_word)) {
            auto word = has_prefix ? old.held_word->text + path->text : path->text;
            auto reading = old.hangul ? Hangul::jamo_reading(word)
                         : has_prefix ? old.held_word->reading + " " + path->reading : path->reading;
            if (!text.empty()) {
                const bool zh_corrected = session->language == VIME_ZH &&
                    ((path->flags & VIME_SPELLING) || (old.held_word && old.held_word->corrected));
                auto keys = old.hangul ? word
                          : ((old.japanese && (path->flags & VIME_SPELLING)) || zh_corrected)
                            ? reading
                          : old.fixed_keys + session->user_keys(consumed);
                if (old.japanese || zh_corrected) std::erase(keys, ' ');
                auto learn_reading = (old.japanese && (path->flags & VIME_SPELLING)) ? keys : reading;
                if (old.japanese) std::erase(learn_reading, ' ');
                std::u32string scalars;
                const bool valid_hangul = !old.hangul ||
                    (decode(word, scalars) && !scalars.empty() && scalars.size() <= 20 &&
                     std::all_of(scalars.begin(), scalars.end(), [](char32_t c) { return c >= U'가' && c <= U'힣'; }));
                if (valid_hangul &&
                    ((!has_prefix && !old.hangul) ||
                     (decode(keys, scalars) && scalars.size() <= max_input &&
                      !learn_reading.empty() && learn_reading.size() <= 1024 && word.size() <= 1024)))
                    selection.emplace(PersonalKey{session->user_language(), std::move(keys),
                                                  std::move(learn_reading), std::move(word), VIME_LEARNED});
            } else if (!next.fixed_keys.empty() && !reading.empty() && !word.empty()) {
                const bool held_corr = (path->flags & VIME_SPELLING) != 0 ||
                                       (old.held_word && old.held_word->corrected);
                next.held_word.emplace(Composition::HeldWord{std::move(reading), std::move(word), held_corr});
            }
        }
        session->commit = std::move(text);
        vime_session::Receipt receipt{std::move(session->composition), revision, session->range,
                                      std::move(selection)};
        session->composition = std::move(next);
        session->changed();
        session->receipt.emplace(std::move(receipt));
        session->direct = std::move(edit);
        *commit = session->commit.c_str();
        return VIME_OK;
    });
}
}
