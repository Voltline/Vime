#include <vime/host.h>
#include <vime/vime.h>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <memory>
#include <random>
#include <string>
#include <string_view>
#include <vector>

namespace fs = std::filesystem;

#define FUZZ_CHECK(expr, step_id, action, resp)                                      \
    do {                                                                               \
        if (!(expr)) {                                                                 \
            std::cerr << "fuzzer invariant failed at line " << __LINE__                \
                      << " step=" << (step_id) << " action=" << (action)               \
                      << " resp=" << std::string_view(resp).substr(0, 400) << '\n';    \
            std::exit(1);                                                              \
        }                                                                              \
    } while (false)

namespace {

int parse_status(std::string_view json) {
    constexpr std::string_view key = "\"status\":";
    if (!json.starts_with('{')) return -1;
    auto at = json.find(key);
    if (at == json.npos) return -1;
    at += key.size();
    int val = 0;
    bool neg = false;
    if (at < json.size() && json[at] == '-') { neg = true; ++at; }
    if (at >= json.size() || json[at] < '0' || json[at] > '9') return -1;
    while (at < json.size() && json[at] >= '0' && json[at] <= '9') {
        val = val * 10 + (json[at] - '0');
        ++at;
    }
    return neg ? -val : val;
}

bool parse_bool(std::string_view json, std::string_view key, bool &out) {
    auto at = json.find(key);
    if (at == json.npos) return false;
    auto tail = json.substr(at + key.size());
    if (tail.starts_with("true")) { out = true; return true; }
    if (tail.starts_with("false")) { out = false; return true; }
    return false;
}

bool parse_u64(std::string_view json, std::string_view key, uint64_t &out) {
    auto at = json.find(key);
    if (at == json.npos) return false;
    auto tail = json.substr(at + key.size());
    if (tail.empty() || tail[0] < '0' || tail[0] > '9') return false;
    uint64_t v = 0;
    size_t i = 0;
    while (i < tail.size() && tail[i] >= '0' && tail[i] <= '9') {
        v = v * 10 + uint64_t(tail[i] - '0');
        ++i;
    }
    out = v;
    return true;
}

size_t utf16_count_utf8(std::string_view utf8) {
    size_t units = 0;
    for (size_t i = 0; i < utf8.size();) {
        const auto b = static_cast<unsigned char>(utf8[i]);
        if (b < 0x80) { ++units; ++i; }
        else if ((b >> 5) == 0x6 && i + 1 < utf8.size()) { ++units; i += 2; }
        else if ((b >> 4) == 0xE && i + 2 < utf8.size()) { ++units; i += 3; }
        else if ((b >> 3) == 0x1E && i + 3 < utf8.size()) { units += 2; i += 4; }
        else { ++units; ++i; }
    }
    return units;
}

bool parse_json_string_utf16_len(std::string_view json, std::string_view key,
                                 bool &is_empty, size_t &utf16_len) {
    auto at = json.find(key);
    if (at == json.npos) return false;
    size_t i = at + key.size();
    std::string decoded_utf8;
    size_t extra_u16 = 0;
    auto hex_val = [](char c) -> int {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    };
    while (i < json.size()) {
        const char ch = json[i++];
        if (ch == '"') {
            utf16_len = utf16_count_utf8(decoded_utf8) + extra_u16;
            is_empty = decoded_utf8.empty() && extra_u16 == 0;
            return true;
        }
        if (ch == '\\') {
            if (i >= json.size()) return false;
            const char esc = json[i++];
            if (esc == 'u') {
                if (i + 4 > json.size()) return false;
                for (int k = 0; k < 4; ++k) if (hex_val(json[i + k]) < 0) return false;
                i += 4;
                ++extra_u16; // each \uXXXX JSON escape represents 1 UTF-16 code unit
            } else {
                decoded_utf8.push_back(esc);
            }
        } else {
            decoded_utf8.push_back(ch);
        }
    }
    return false;
}

size_t count_candidates(std::string_view json) {
    auto at = json.find("\"candidates\":[");
    if (at == json.npos) return 0;
    at += 14;
    if (at < json.size() && json[at] == ']') return 0;
    size_t n = 0;
    for (size_t pos = at; (pos = json.find("{\"text\":", pos)) != json.npos; pos += 8) ++n;
    return n;
}

std::string pick_token(std::mt19937_64 &rng, const std::vector<std::string_view> &pool) {
    return std::string(pool[rng() % pool.size()]);
}

void fuzz_glide_and_touch(const char *dict_path, size_t steps, uint64_t seed) {
    vime_dictionary *dict = nullptr;
    if (vime_dictionary_map(dict_path, &dict) != VIME_OK) std::exit(2);
    vime_session *s = nullptr;
    if (vime_session_create(dict, VIME_ENGLISH, &s) != VIME_OK) std::exit(2);
    vime_dictionary_close(dict);

    std::array<vime_point, 26> keys{};
    constexpr std::string_view rows[] = {"qwertyuiop", "asdfghjkl", "zxcvbnm"};
    constexpr float ox[] = {0.f, .5f, 1.5f};
    for (size_t r = 0; r < 3; ++r)
        for (size_t c = 0; c < rows[r].size(); ++c)
            keys[rows[r][c] - 'a'] = {ox[r] + float(c), float(r)};

    std::mt19937_64 rng(seed ^ 0x9E3779B97F4A7C15ULL);
    std::uniform_real_distribution<float> jitter(-0.35f, 0.35f);
    std::vector<vime_point> trace;
    uint64_t stale_rev = 0;
    const char *commit = nullptr;

    for (size_t i = 0; i < steps; ++i) {
        const auto op = rng() % 8;
        if (op < 2) {
            const char *words[] = {"hello", "world", "good", "well", "pool", "poll", "swift", "dont", "is", "us"};
            std::string_view w = words[rng() % 10];
            trace.clear();
            for (char c : w) {
                const auto p = keys[c - 'a'];
                trace.push_back({p.x + jitter(rng), p.y + jitter(rng)});
                trace.push_back({p.x + jitter(rng) * 0.3f, p.y + jitter(rng) * 0.3f});
            }
            const auto st = vime_glide(s, trace.data(), trace.size(), nullptr);
            FUZZ_CHECK(st == VIME_OK || st == VIME_INVALID_INPUT, i, "glide", "");
        } else if (op == 2) {
            const char ch = char('a' + (rng() % 26));
            const auto p = keys[ch - 'a'];
            const auto st = vime_touch(s, {p.x + jitter(rng), p.y + jitter(rng)}, nullptr);
            if (st == VIME_OK) {
                vime_edit ed{};
                (void)vime_take_edit(s, &ed);
            }
        } else if (op == 3) {
            const char *toks[] = {"h", "e", "l", "o", "w", " ", "!", "dont", "Hello"};
            const char *t = toks[rng() % 9];
            const auto st = vime_type(s, t, std::string_view(t).size());
            if (st == VIME_OK) {
                vime_edit ed{};
                (void)vime_take_edit(s, &ed);
            }
        } else if (op == 4) {
            if (vime_backspace(s) == VIME_OK) {
                vime_edit ed{};
                (void)vime_take_edit(s, &ed);
            }
        } else if (op == 5) {
            const uint32_t cnt = vime_candidate_count(s);
            if (cnt) {
                vime_candidate c{};
                if (vime_candidate_at(s, uint32_t(rng() % cnt), &c) == VIME_OK) {
                    stale_rev = c.revision;
                    if (vime_select(s, c.revision, c.index, &commit) == VIME_OK) {
                        vime_edit ed{};
                        (void)vime_take_edit(s, &ed);
                        if ((rng() % 3) == 0 && vime_restore(s, c.revision, commit) == VIME_OK) {
                            vime_edit ed2{};
                            (void)vime_take_edit(s, &ed2);
                        }
                    }
                }
            }
        } else if (op == 6 && stale_rev) {
            vime_reset(s);
            const auto st = vime_select(s, stale_rev, 0, &commit);
            FUZZ_CHECK(st == VIME_STALE && !commit, i, "english_stale", "");
            stale_rev = 0;
        } else {
            vime_reset(s);
        }
        const char *pre = vime_direct_prefix(s);
        FUZZ_CHECK(pre != nullptr, i, "direct_prefix", "");
    }
    vime_session_destroy(s);
}

} // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::cerr << "usage: vime-fuzzer <vdict> [--steps N] [--seed S]\n";
        return 2;
    }
    size_t steps = 3000;
    uint64_t seed = 20261214;
    for (int i = 2; i < argc; ++i) {
        const std::string_view arg(argv[i]);
        if (arg == "--steps" && i + 1 < argc) steps = std::stoull(argv[++i]);
        else if (arg == "--seed" && i + 1 < argc) seed = std::stoull(argv[++i]);
    }

    const fs::path dir = fs::temp_directory_path() /
                         ("vime_fuzz_" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    fs::create_directories(dir);
    const fs::path store_path = dir / "personal.vusr";

    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(
        vime_host_open_with_store(argv[1], nullptr, store_path.c_str()), vime_host_close);
    if (!host) return 2;

    std::mt19937_64 rng(seed);
    uint64_t event_id = 1;
    uint64_t stale_rev = 0;
    uint64_t last_learn_rev = 0;
    std::string last_reconvert;
    std::string last_inserted;
    bool in_english_toggle = false;

    struct Mode { int lang; int layout; };
    constexpr Mode modes[] = {
        {0, 0}, {0, 1}, {0, 2}, {0, 3}, {0, 4}, {0, 5}, {0, 6}, {0, 7},
        {1, 0}, {1, 1},
        {2, 0}, {2, 1}
    };
    constexpr const char *schemes[] = {"flypy", "ziranma", "mspy", "sogou", "abc", "pyjj"};

    const std::vector<std::string_view> zh_keys{"n", "i", "h", "a", "o", "s", "j", "e", "x", "'", "v", "1", "0", "N", "S", "ni", "hao", "zhong"};
    const std::vector<std::string_view> t9_keys{"2", "3", "4", "5", "6", "7", "8", "9", "'"};
    const std::vector<std::string_view> sp_keys{"n", "i", "h", "c", "k", "d", "u", "v", ";", "'"};
    const std::vector<std::string_view> bp_keys{"ㄋ", "ㄧ", "ˇ", "ㄏ", "ㄠ", "ˊ", "ˋ", "ㄓ", "ㄍ"};
    const std::vector<std::string_view> shape_keys{"o", "n", "f", "w", "q", "i", "z", "d", "k"};
    const std::vector<std::string_view> jp_keys{"n", "e", "i", "h", "o", "u", "1", "2", "5", "x"};
    const std::vector<std::string_view> ro_keys{"k", "y", "o", "u", "h", "a", "n", "t", "s", "-", "'", "G", "B"};
    const std::vector<std::string_view> kana_pad{"か", "な", "き", "ょ", "う", "ー", "は", "ん", "1"};
    const std::vector<std::string_view> ko_keys{"ㅎ", "ㅏ", "ㄴ", "ㄱ", "ㅡ", "ㄹ", "ㅗ", "ㄷ", "ㅣ", "ㅐ", "ㅃ", "ㄲ", "ㅒ", "ㅇ", "ㅔ", "ㅅ"};
    const std::vector<std::string_view> cji_keys{"ㄱ", "ㄴ", "ㄷ", "ㅂ", "ㅅ", "ㅇ", "ㅈ", "ㅣ", "ㆍ", "ㅡ"};
    const std::vector<std::string_view> en_keys{"h", "e", "l", "o", "w", "r", "d", " ", "1", ".", "Hello"};

    Mode cur{0, 0};
    uint64_t last_rev = 0;
    auto check_resp = [&](size_t step, const char *action, const char *resp, bool must_be_clean = false) {
        FUZZ_CHECK(resp != nullptr, step, action, "<null>");
        std::string_view json(resp);
        const int status = parse_status(json);
        FUZZ_CHECK(status == VIME_OK || status == VIME_INVALID_INPUT || status == VIME_OUT_OF_RANGE ||
                   status == VIME_STALE || status == VIME_UNSUPPORTED,
                   step, action, json);
        if (status != VIME_OK) {
            FUZZ_CHECK(json.find("\"edits\":[]") != json.npos, step, action, json);
        }
        bool composing = false;
        uint64_t caret = 0, rev = 0;
        bool pre_empty = false;
        size_t pre_u16 = 0;
        FUZZ_CHECK(parse_bool(json, "\"composing\":", composing), step, action, json);
        FUZZ_CHECK(parse_json_string_utf16_len(json, "\"preedit\":\"", pre_empty, pre_u16), step, action, json);
        FUZZ_CHECK(parse_u64(json, "\"caret\":", caret), step, action, json);
        FUZZ_CHECK(parse_u64(json, "\"revision\":", rev), step, action, json);
        if (!composing) {
            FUZZ_CHECK(pre_empty && caret == 0, step, action, json);
        } else {
            FUZZ_CHECK(caret <= pre_u16, step, action, json);
        }
        if (must_be_clean) {
            FUZZ_CHECK(status == VIME_OK && !composing && pre_empty && caret == 0, step, action, json);
        }
        uint64_t lrev = 0;
        if (parse_u64(json, "\"learningRevision\":", lrev) && lrev) last_learn_rev = lrev;
        if (rev) last_rev = rev;
        in_english_toggle = (json.find("\"language\":\"english\"") != json.npos);
        return std::pair<int, uint64_t>{status, rev};
    };

    check_resp(0, "startInput", vime_host_send(host.get(), "startInput", 0, 0, "", 0), true);
    check_resp(0, "privateInput", vime_host_send(host.get(), "privateInput", 0, 0, "", 0));

    const auto start_t = std::chrono::steady_clock::now();
    for (size_t step = 1; step <= steps; ++step) {
        if ((step % 50) == 0) {
            const char *cmd = (rng() & 1) ? "clearComposition" : "startInput";
            const char *r = vime_host_send(host.get(), cmd, 0, 0, "", 0);
            check_resp(step, cmd, r, true);
            if (std::string_view(cmd) == "startInput")
                check_resp(step, "privateInput", vime_host_send(host.get(), "privateInput", (rng() % 5 == 0) ? 1 : 0, 0, "", 0));
            continue;
        }
        if (stale_rev && (step % 40) == 7) {
            check_resp(step, "clearComposition_stale", vime_host_send(host.get(), "clearComposition", 0, 0, "", 0), true);
            const char *sr = vime_host_send(host.get(), "select", 0, 0, "", stale_rev);
            auto [st, _] = check_resp(step, "stale_select", sr);
            FUZZ_CHECK(st == VIME_STALE, step, "stale_select", sr);
            stale_rev = 0;
            continue;
        }

        const auto op = rng() % 100;
        if (op < 36) {
            // Type or pad stroke appropriate to current layout (plus occasional cross-script fuzz).
            if (in_english_toggle) {
                std::string k = pick_token(rng, en_keys);
                check_resp(step, "type_en", vime_host_send(host.get(), "type", 0, 0, k.c_str(), 0));
            } else if (cur.lang == 2 && cur.layout == 1) {
                if ((rng() % 5) == 0) {
                    const char *cmd = (rng() & 1) ? "cheonjiinNext" : "cheonjiinPunctuation";
                    check_resp(step, cmd, vime_host_send(host.get(), cmd, 0, 0, "", 0));
                } else {
                    std::string k = pick_token(rng, cji_keys);
                    check_resp(step, "cheonjiin", vime_host_send(host.get(), "cheonjiin", 0, 0, k.c_str(), 0));
                }
            } else if (cur.lang == 1 && cur.layout == 1) {
                const auto sub = rng() % 6;
                if (sub < 3) {
                    const char *r = vime_host_send(host.get(), "kana", int(rng() % 10), int(rng() % 5), "", 0);
                    check_resp(step, "kana", r);
                } else if (sub == 3) {
                    const char *cmd = (rng() & 1) ? "kanaModifier" : ((rng() & 1) ? "kanaUndo" : "kanaAdvance");
                    check_resp(step, cmd, vime_host_send(host.get(), cmd, 0, 0, "", 0));
                } else {
                    std::string k = pick_token(rng, kana_pad);
                    check_resp(step, "type_kana", vime_host_send(host.get(), "type", 0, 0, k.c_str(), 0));
                }
            } else {
                const auto &pool = cur.lang == 2 ? ko_keys
                    : cur.lang == 1 ? ro_keys
                    : cur.layout == 1 ? t9_keys
                    : cur.layout == 2 ? sp_keys
                    : cur.layout == 3 ? bp_keys
                    : cur.layout == 7 ? jp_keys
                    : (cur.layout == 4 || cur.layout == 5 || cur.layout == 6) ? shape_keys
                    : zh_keys;
                std::string k = pick_token(rng, pool);
                const char *r = vime_host_send(host.get(), "type", 0, 0, k.c_str(), 0);
                auto [st, rev] = check_resp(step, "type", r);
                if (st == VIME_OK && count_candidates(r) > 0 && !stale_rev) stale_rev = rev;
            }
        } else if (op < 46) {
            // Select candidate or expanded candidate or chooseCharacter / forgetCandidate.
            const char *st_json = vime_host_send(host.get(), "state", 0, 0, "", 0);
            auto [_, rev] = check_resp(step, "state", st_json);
            const size_t cnt = count_candidates(st_json);
            const int idx = cnt ? int(rng() % cnt) : int(rng() % 3);
            const auto sub = rng() % 5;
            if (sub == 0) {
                check_resp(step, "candidateActions", vime_host_send(host.get(), "candidateActions", idx, 0, "", 0));
                std::string off = std::to_string(rng() % 3);
                check_resp(step, "chooseCharacter", vime_host_send(host.get(), "chooseCharacter", idx, 0, off.c_str(), 0));
            } else if (sub == 1) {
                check_resp(step, "expandedCandidates", vime_host_send(host.get(), "expandedCandidates", 32, 0, "", 0));
                check_resp(step, "selectExpanded", vime_host_send(host.get(), "selectExpanded", idx, 0, "", 0));
                check_resp(step, "setExpanded", vime_host_send(host.get(), "setExpanded", 0, 0, "", 0));
            } else if (sub == 2) {
                check_resp(step, "forgetCandidate", vime_host_send(host.get(), "forgetCandidate", idx, 0, "", 0));
            } else {
                const uint64_t use_rev = (rng() & 1) ? rev : 0;
                const char *sr = vime_host_send(host.get(), "select", idx, 0, "", use_rev);
                check_resp(step, "select", sr);
                if (cnt) last_inserted = "x";
            }
        } else if (op < 55) {
            check_resp(step, "backspace", vime_host_send(host.get(), "backspace", 0, 0, "", 0));
        } else if (op < 63) {
            if (op < 58) {
                check_resp(step, "deleteStepsBegin", vime_host_send(host.get(), "deleteStepsBegin", 0, 0, "", 0));
            } else {
                int delta = int(rng() % 7) - 3;
                if (!delta) delta = -1;
                check_resp(step, "deleteStep", vime_host_send(host.get(), "deleteStep", delta, 0, "", 0));
            }
        } else if (op < 70) {
            int pos = int(rng() % 20);
            check_resp(step, "moveCaret", vime_host_send(host.get(), "moveCaret", pos, 0, "", 0));
        } else if (op < 77) {
            const char *cmd = op < 73 ? "space" : (op < 75 ? "spaceAlternate" : (op == 75 ? "enter" : "confirm"));
            check_resp(step, cmd, vime_host_send(host.get(), cmd, 0, 0, "", 0));
        } else if (op < 82) {
            int delta = int(rng() % 5) - 2;
            const char *cmd = (rng() & 1) ? "adjustRange" : "setRange";
            const int val = std::string_view(cmd) == "setRange" ? int(rng() % 10) : delta;
            check_resp(step, cmd, vime_host_send(host.get(), cmd, val, 0, "", 0));
        } else if (op < 87) {
            const char *lits[] = {".", "1", ",", "!", "?", "2026"};
            check_resp(step, "insertLiteral", vime_host_send(host.get(), "insertLiteral", 0, 0, lits[rng() % 6], 0));
        } else if (op < 92) {
            if (op == 87) {
                const char *r = vime_host_send(host.get(), "toggleEnglish", 0, 0, "", 0);
                check_resp(step, "toggleEnglish", r);
            } else if (op == 88) {
                const bool was_en = in_english_toggle;
                check_resp(step, "togglePrimaryVariant", vime_host_send(host.get(), "togglePrimaryVariant", 0, 0, "", 0));
                if (was_en && !in_english_toggle && cur.lang == 1) cur.layout = 0;
            } else {
                cur = modes[rng() % std::size(modes)];
                check_resp(step, "setMode", vime_host_send(host.get(), "setMode", cur.lang, cur.layout, "", 0));
                if (cur.lang == 0 && cur.layout == 2) {
                    check_resp(step, "shuangpinScheme", vime_host_send(host.get(), "shuangpinScheme", 0, 0, schemes[rng() % 6], 0));
                }
            }
        } else if (op < 96) {
            const int sub = int(rng() % 4);
            if (sub == 0) {
                check_resp(step, "reconvertCommit", vime_host_send(host.get(), "reconvertCommit", 0, 0, "", 0));
            } else if (sub == 1) {
                const char *sels[] = {"你好", "日本", "한글"};
                last_reconvert = sels[rng() % 3];
                check_resp(step, "selectionReading", vime_host_send(host.get(), "selectionReading", int(rng() & 1), 0, last_reconvert.c_str(), 0));
            } else if (sub == 2 && !last_reconvert.empty()) {
                check_resp(step, "restoreSelection", vime_host_send(host.get(), "restoreSelection", 0, 0, last_reconvert.c_str(), 0));
            } else {
                check_resp(step, "dismissSuggestions", vime_host_send(host.get(), "dismissSuggestions", 0, 0, "", 0));
            }
        } else {
            const int sub = int(rng() % 5);
            if (sub == 0 && last_learn_rev) {
                auto ev = std::to_string(event_id++);
                check_resp(step, "acknowledge", vime_host_send(host.get(), "acknowledge", 0, 0, ev.c_str(), last_learn_rev));
                last_learn_rev = 0;
            } else if (sub == 1) {
                const int bits = int(rng() & ((VIME_PREF_NO_RADICAL << 1) - 1));
                check_resp(step, "configure", vime_host_send(host.get(), "configure", bits, 0, "", 0));
            } else if (sub == 2) {
                const uint64_t sug_rev = (rng() & 1) ? 0 : last_rev;
                check_resp(step, "setSuggestions", vime_host_send(host.get(), "setSuggestions", 0, 0, "は\nを\n好", sug_rev));
            } else if (sub == 3) {
                check_resp(step, "handleMemoryPressure", vime_host_send(host.get(), "handleMemoryPressure", 0, 0, "", 0));
            } else {
                check_resp(step, "setLeftContext", vime_host_send(host.get(), "setLeftContext", 0, 0, "你好日本", 0));
            }
        }
    }

    const auto elapsed = std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now() - start_t).count();
    const double avg_us = elapsed / double(steps);
    fuzz_glide_and_touch(argv[1], std::max<size_t>(100, steps / 10), seed);

    host.reset();
    std::error_code ec;
    fs::remove_all(dir, ec);

    std::cout << "fuzzer passed: steps=" << steps << " seed=" << seed << " avg_us=" << avg_us << '\n';
    if (avg_us > 2000.0) {
        std::cerr << "fuzzer step latency exceeded 2000 us budget: " << avg_us << '\n';
        return 1;
    }
    return 0;
}
