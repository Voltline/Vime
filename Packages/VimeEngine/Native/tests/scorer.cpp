#include <vime/scorer.h>
#include "host_scorer.hpp"
#include <future>
#include <cmath>
#include <cstdlib>
#include <iostream>
#include <string>

#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)

static void exercise(const std::string &root, uint32_t language) {
    CHECK(vime::HostScorer::installed(root, language));
    CHECK(!vime::HostScorer::installed(root + "/missing", language));
    const bool ja = language == VIME_JA;
    auto weights = root + (ja ? "/TinyJapaneseV6" : "/TinyChineseV2") + "KVBatchV4FP32KVINT8.mlmodelc/model.vimeml";
    auto tokenizer = root + (ja ? "/VimeJapaneseTokenizerV6.model" : "/VimeChineseTokenizerV1.model");
    vime_scorer *s = nullptr;
    CHECK(vime_scorer_open(language, tokenizer.c_str(), tokenizer.c_str(), &s) == VIME_INVALID_INPUT && !s);
    CHECK(vime_scorer_open(language, weights.c_str(), tokenizer.c_str(), &s) == VIME_OK);
    const char *answers[] = {ja ? "東京" : "你好", ja ? "東響" : "你号"};
    const char *reverse[] = {answers[1], answers[0]};
    const char *reading = ja ? "とうきょう" : "";
    const char *context = ja ? "明日は" : "我说";
    float first[2], cached[2], swapped[2];
    CHECK(vime_scorer_score(s, "", reading, answers, 2, first) == VIME_OK);
    CHECK(first[0] > first[1] && first[0] <= 0 && std::isfinite(first[1]));
    CHECK(vime_scorer_score(s, context, reading, answers, 2, first) == VIME_OK);
    CHECK(vime_scorer_score(s, context, reading, answers, 2, cached) == VIME_OK);
    vime_scorer_reset(s);
    CHECK(vime_scorer_score(s, context, reading, reverse, 2, swapped) == VIME_OK);
    for (size_t i = 0; i < 2; ++i) {
        CHECK(std::abs(first[i] - cached[i]) < 0.001f);
        CHECK(std::abs(first[i] - swapped[1-i]) < 0.001f);
    }
    const char *invalid[] = {answers[0], ""};
    CHECK(vime_scorer_score(s, context, reading, invalid, 2, first) == VIME_INVALID_INPUT);
    CHECK(std::abs(first[0] - cached[0]) < 0.001f);
    CHECK(vime_scorer_score(s, "", reading, answers, 17, first) == VIME_INVALID_ARGUMENT);
    vime_scorer_close(s);
}

static void background(const std::string &root, const char *dictionary) {
    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(vime_host_open(dictionary), vime_host_close);
    CHECK(host);
    auto send = [&](const char *name, int value = 0, const char *text = "") {
        auto frame = vime_host_send(host.get(), name, value, 0, text, 0);
        CHECK(frame && std::string_view(frame).starts_with("{\"status\":0,"));
    };
    vime::HostScorer model;
    vime::RankInput mixed;
    mixed.language = VIME_ZH;
    mixed.candidates = {"手机壳", "手机"};
    mixed.mixed_corrections = 2;
    auto neutral = model.score(root, mixed, "");
    CHECK(neutral.size() == 2 && neutral[0] <= neutral[1]);
    auto contextual = model.score(root, mixed, "刚买了一部新");
    CHECK(contextual.size() == 2 && contextual[1] < contextual[0]);
    vime::RankInput job;
    for (int language : {0, 1}) {
        send("startInput");
        send("setMode", language);
        send("type", 0, language ? "kanji" : "nihao");
        CHECK(vime::rank_input(host.get(), 0, 10000000, job) == VIME_UNSUPPORTED && job.candidates.empty());
        send("privateInput", 0);
        for (int pass = 0; pass < 3; ++pass) {
            send("clearComposition");
            send("type", 0, language ? "kanji" : "nihao");
            CHECK(vime::rank_input(host.get(), 0, 10000000, job) == VIME_OK);
            CHECK(job.candidates.size() >= 2 && job.reading == (language ? "かんじ" : ""));
            auto answer = std::async(std::launch::async, [&, job] {
                return model.score(root, job, language ? "次の" : "我说");
            });
            if (pass == 0) send("backspace");
            if (pass == 1) send("rankFreeze");
            auto costs = answer.get();
            CHECK(costs.size() == job.candidates.size());
            auto result = vime::apply_rank(host.get(), job.revision, costs);
            CHECK(bool(result) == (pass == 2));
            if (result) CHECK(std::string_view(result).find("\"edits\":[]") != std::string_view::npos);
            CHECK(!vime::apply_rank(host.get(), job.revision, costs));
        }
        model.reset();
    }
    model.release();
}

int main(int argc, char **argv) {
    CHECK(argc == 3);
    background(argv[1], argv[2]);
    exercise(argv[1], VIME_ZH);
    exercise(argv[1], VIME_JA);
}
