#pragma once
#include <vime/scorer.h>
#include <chrono>
#include <cmath>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

// Offline comparison only. The host normally submits the copied strings
// to a worker and freezes the session before displaying a candidate list.
class Scoring {
    std::unique_ptr<vime_scorer, decltype(&vime_scorer_close)> model{nullptr, vime_scorer_close};
    uint32_t language = 0;
public:
    bool open(std::string_view lang, const char *file, const char *tokens) {
        language = lang == "zh" ? VIME_ZH : lang == "ja" ? VIME_JA : 0;
        vime_scorer *p = nullptr;
        if (vime_scorer_open(language, file, tokens, &p) != VIME_OK) return false;
        model.reset(p);
        return true;
    }

    void rank(vime_session *s, uint32_t layout) {
        if (!model) return;
        bool japanese = layout == VIME_JA || layout == VIME_ROMAJI;
        // The Mandarin model does not cover Cantonese or radical codes.
        bool mandarin = layout == VIME_ZH || layout == VIME_NINE_KEY ||
                        layout == VIME_SHUANGPIN || layout == VIME_BOPOMOFO;
        if (language == VIME_JA ? !japanese : !mandarin) return;
        vime_rank_batch batch{};
        using Clock = std::chrono::steady_clock;
        auto start = Clock::now();
        // A long deadline captures raw runtimes, including cold inference.
        if (vime_rank_begin(s, 8, 30000000, &batch) != VIME_OK) return;
        std::vector<std::string> candidates;
        std::string reading;
        for (uint32_t i = 0; i < batch.count; ++i) {
            vime_candidate c{};
            if (vime_candidate_at(s, i, &c) != VIME_OK) return;
            candidates.emplace_back(c.text);
            if (japanese && !i) {
                reading = c.reading;
                std::erase(reading, ' ');
            }
        }
        std::vector<const char *> labels;
        for (auto &item : candidates) labels.push_back(item.c_str());
        std::vector<float> scores(batch.count);
        auto status = vime_scorer_score(model.get(), "", reading.c_str(), labels.data(), batch.count, scores.data());
        if (status == VIME_OK) {
            const auto best = *std::max_element(scores.begin(), scores.end());
            std::vector<int32_t> costs;
            for (auto value : scores)
                costs.push_back(int32_t(std::round(std::min(50000.f, 256.f * (best - value)))));
            status = vime_rank_finish(s, batch.revision, costs.data(), batch.count);
        }
        auto us = std::chrono::duration_cast<std::chrono::microseconds>(Clock::now() - start).count();
        std::cout << "  score=" << status << " us=" << us << " rows=" << batch.count;
        if (status == VIME_OK) for (auto value : scores) std::cout << ' ' << value;
        std::cout << '\n';
    }
};
