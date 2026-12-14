#include <vime/scorer.h>
#include <VimeMLRuntime.h>
#include <VimeSentencePiece.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

namespace {
using Tokens = std::vector<int32_t>;
constexpr int32_t bos = 2, eos = 3, context_marker = 4, reading_marker = 5, output_marker = 6;
constexpr int context_limit = 128, vocabulary = 12288;

// The portable VimeML runner also accepts other architectures. Bounds here
// describe the two packages supported by this adapter, before allocating KV.
bool supported(const char *path) {
    std::ifstream file(path, std::ios::binary | std::ios::ate);
    if (!file || file.tellg() != 22703680) return false;
    constexpr std::array<uint32_t, 10> expected{
        0x314c4d56, 1, vocabulary, context_limit, 384, 6, 9, 960, 64, 32};
    std::array<uint32_t, 10> header{};
    file.seekg(0);
    return file.read(reinterpret_cast<char *>(header.data()), sizeof(header)) && header == expected;
}

struct Prefix {
    Tokens tokens;
    std::vector<float> key, value;
};
}

struct vime_scorer {
    uint32_t language;
    std::unique_ptr<VimeMLModel, decltype(&vimeml_free)> model{nullptr, vimeml_free};
    std::unique_ptr<void, decltype(&vime_sp_destroy)> tokenizer{nullptr, vime_sp_destroy};
    Prefix cache;

    bool encode(const std::string &text, Tokens &out) {
        if (text.empty()) return true;
        int32_t *data = nullptr;
        size_t n = 0;
        if (text.size() > 1024 || !vime_sp_encode(tokenizer.get(), text.data(), text.size(), &data, &n))
            return false;
        std::unique_ptr<void, decltype(&vime_sp_free)> ids(data, vime_sp_free);
        if (!n || n > context_limit || std::any_of(data, data + n, [](auto id) { return id <= output_marker; }))
            return false;
        char *decoded = nullptr;
        size_t bytes = 0;
        if (!vime_sp_decode(tokenizer.get(), data, n, &decoded, &bytes)) return false;
        std::unique_ptr<void, decltype(&vime_sp_free)> result(decoded, vime_sp_free);
        if (std::string_view(decoded, bytes) != text) return false;
        out.insert(out.end(), data, data + n);
        return true;
    }

    vime_status score(const char *context, const char *reading, const char *const *texts,
                      uint32_t count, float *scores) {
        const bool japanese = language == VIME_JA;
        Tokens prompt{bos};
        if (japanese) prompt.push_back(context_marker);
        if (!encode(context, prompt)) return VIME_INVALID_INPUT;
        if (japanese) {
            prompt.push_back(reading_marker);
            if (!*reading || !encode(reading, prompt)) return VIME_INVALID_INPUT;
            prompt.push_back(output_marker);
        }
        const size_t prompt_size = prompt.size();
        size_t common = prompt_size, longest = 0;
        std::vector<Tokens> rows(count);
        for (uint32_t i = 0; i < count; ++i) {
            if (!texts[i] || !*texts[i]) return VIME_INVALID_INPUT;
            auto &row = rows[i];
            if (japanese) {
                row = prompt;
                if (!encode(texts[i], row)) return VIME_INVALID_INPUT;
                row.push_back(eos);
            } else {
                // Joint encoding may merge the last context piece with
                // the answer. Use the same scoring boundary for every row.
                row.push_back(bos);
                if (!encode(std::string(context) + texts[i], row)) return VIME_INVALID_INPUT;
                common = size_t(std::mismatch(prompt.begin(), prompt.begin() + common,
                                              row.begin(), row.end()).first - prompt.begin());
            }
            longest = std::max(longest, row.size());
        }
        if (longest > context_limit + 1 || !common) return VIME_OUT_OF_RANGE;
        const int32_t prefix = int32_t(common - 1), width = int32_t(longest - common);
        if (width < 1 || width * count > 256) return VIME_OUT_OF_RANGE;
        const int32_t strides[] = {width, 1};
        const int32_t kv[] = {6 * prefix * 64, 6 * prefix * 64, prefix * 64, 64, 1};
        Tokens inputs(count * width), targets(count * width);
        for (uint32_t i = 0; i < count; ++i) {
            const auto &row = rows[i];
            if (row.size() <= common) return VIME_INVALID_INPUT;
            std::copy(row.begin() + prefix, row.end() - 1, inputs.begin() + i * width);
            std::copy(row.begin() + common, row.end(), targets.begin() + i * width);
        }
        prompt.resize(prefix);
        if (prompt != cache.tokens) {
            Prefix fresh;
            fresh.tokens = std::move(prompt);
            fresh.key.resize(9 * 6 * prefix * 64);
            fresh.value.resize(fresh.key.size());
            if (prefix && vimeml_prefix(model.get(), prefix, fresh.tokens.data(), 0, 0, nullptr, nullptr,
                                        nullptr, nullptr, fresh.key.data(), fresh.value.data()))
                return VIME_INVALID_INPUT;
            cache = std::move(fresh);
        }
        std::vector<float> values(count * width);
        if (vimeml_score(model.get(), int32_t(count), width, inputs.data(), strides, targets.data(), strides,
                         prefix, prefix, cache.key.data(), kv, cache.value.data(), kv, values.data()))
            return VIME_INVALID_INPUT;
        std::array<float, 16> sums{};
        for (uint32_t i = 0; i < count; ++i) {
            for (size_t t = 0; t < rows[i].size() - common; ++t) sums[i] += values[i * width + t];
            if (!std::isfinite(sums[i])) return VIME_INVALID_INPUT;
        }
        std::copy_n(sums.begin(), count, scores);
        return VIME_OK;
    }
};

vime_status vime_scorer_open(uint32_t language, const char *weights, const char *tokenizer,
                             vime_scorer **out) {
    if (!out) return VIME_INVALID_ARGUMENT;
    *out = nullptr;
    if (!weights || !tokenizer || (language != VIME_JA && language != VIME_ZH)) return VIME_INVALID_ARGUMENT;
    try {
        if (!supported(weights)) return VIME_INVALID_INPUT;
        auto s = std::make_unique<vime_scorer>();
        s->language = language;
        s->tokenizer.reset(vime_sp_load(tokenizer, vocabulary));
        if (!s->tokenizer) return VIME_INVALID_INPUT;
        s->model.reset(vimeml_load(weights));
        if (!s->model) return VIME_INVALID_INPUT;
        *out = s.release();
        return VIME_OK;
    } catch (const std::bad_alloc &) { return VIME_NO_MEMORY; }
    catch (...) { return VIME_INVALID_INPUT; }
}

void vime_scorer_close(vime_scorer *s) { delete s; }
void vime_scorer_reset(vime_scorer *s) { if (s) s->cache = {}; }

vime_status vime_scorer_score(vime_scorer *s, const char *context, const char *reading,
                              const char *const *texts, uint32_t count, float *scores) {
    if (!s || !context || !reading || !texts || count < 2 || count > 16 || !scores)
        return VIME_INVALID_ARGUMENT;
    try { return s->score(context, reading, texts, count, scores); }
    catch (const std::bad_alloc &) { return VIME_NO_MEMORY; }
    catch (...) { return VIME_INVALID_INPUT; }
}
