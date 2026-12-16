#pragma once
#include "rank.hpp"
#include <vime/scorer.h>
#include <algorithm>
#include <cmath>
#include <filesystem>
#include <memory>

namespace vime {
// Owned by one worker. Keeps optional Chinese and Japanese scorers so both can
// be preloaded and queried without unloading the other during mixed input.
class HostScorer {
    using Handle = std::unique_ptr<vime_scorer, decltype(&vime_scorer_close)>;
    Handle zh{nullptr, vime_scorer_close};
    Handle ja{nullptr, vime_scorer_close};

    Handle &slot(uint32_t language) { return language == VIME_JA ? ja : zh; }
    const Handle &slot(uint32_t language) const { return language == VIME_JA ? ja : zh; }

    static std::pair<std::string, std::string> paths(const std::string &directory, uint32_t language) {
        const bool japanese = language == VIME_JA;
        auto file = directory + (japanese ? "/TinyJapaneseV6" : "/TinyChineseV2")
            + "KVBatchV4FP32KVINT8.mlmodelc/model.vimeml";
        auto tokens = directory + (japanese ? "/VimeJapaneseTokenizerV6.model" : "/VimeChineseTokenizerV1.model");
        return {std::move(file), std::move(tokens)};
    }

public:
    // Check once at installation/open, never on the keystroke path.
    static bool installed(const std::string &directory, uint32_t language) {
        if (directory.empty() || (language != VIME_ZH && language != VIME_JA)) return false;
        const auto [file, tokens] = paths(directory, language);
        std::error_code ec;
        return std::filesystem::is_regular_file(file, ec) && std::filesystem::is_regular_file(tokens, ec);
    }
    void release() {
        zh.reset();
        ja.reset();
    }
    void release(uint32_t language) {
        if (language == VIME_ZH || language == VIME_JA) slot(language).reset();
    }
    void reset() {
        if (zh) vime_scorer_reset(zh.get());
        if (ja) vime_scorer_reset(ja.get());
    }
    bool ready(uint32_t language) const {
        return (language == VIME_ZH || language == VIME_JA) && static_cast<bool>(slot(language));
    }
    bool preload(const std::string &directory, uint32_t language) {
        if (directory.empty() || (language != VIME_ZH && language != VIME_JA)) return false;
        auto &target = slot(language);
        if (target) return true;
        const auto [file, tokens] = paths(directory, language);
        vime_scorer *raw = nullptr;
        if (vime_scorer_open(language, file.c_str(), tokens.c_str(), &raw) != VIME_OK) return false;
        target.reset(raw);
        return true;
    }
    std::vector<int32_t> score(const std::string &directory, const RankInput &job, const std::string &context) {
        if (job.candidates.size() < 2 || job.candidates.size() > 8 ||
            (job.language != VIME_ZH && job.language != VIME_JA)) return {};
        if (!preload(directory, job.language)) return {};
        auto *model = slot(job.language).get();
        std::vector<const char *> items;
        for (auto &text : job.candidates) items.push_back(text.c_str());
        std::vector<float> values(items.size());
        if (vime_scorer_score(model, context.c_str(), job.reading.c_str(), items.data(),
                              uint32_t(items.size()), values.data()) != VIME_OK) return {};
        // ChineseSentenceCorrection.partialLeadMargin, in model log units.
        constexpr float partial_margin = 4.0f;
        for (size_t i = 1; i < values.size(); ++i) {
            if ((job.mixed_corrections & (1u << i)) &&
                (context.empty() || values[i] - values.front() <= partial_margin))
                values[i] = std::min(values[i], values.front());
        }
        const auto best = *std::max_element(values.begin(), values.end());
        std::vector<int32_t> costs;
        for (float value : values) {
            if (!std::isfinite(value)) return {};
            costs.push_back(int32_t(std::round(std::min(50000.f, 256.f * (best - value)))));
        }
        return costs;
    }
};
} // namespace vime
