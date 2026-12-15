#include "vime/vime.h"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <fstream>
#include <iostream>
#include <random>
#include <string>
#include <string_view>
#include <vector>

using Layout = std::array<vime_point, 26>;

static Layout keyboard() {
    Layout keys{};
    constexpr std::string_view rows[] = {"qwertyuiop", "asdfghjkl", "zxcvbnm"};
    constexpr float x[] = {0, .5, 1.5};
    for (size_t i=0; i<3; ++i) for (size_t j=0; j<rows[i].size(); ++j)
        keys[rows[i][j]-'a'] = {x[i]+float(j), float(i)};
    return keys;
}

static std::vector<vime_point> trace(const Layout &layout, std::string word, float noise, std::mt19937 &gen) {
    std::normal_distribution<float> offset;
    std::vector<vime_point> stops;
    for (char c : word) {
        if (c == '\'') continue;
        if ('A' <= c && c <= 'Z') c += 32;
        if (c < 'a' || c > 'z') return {};
        auto point = layout[c-'a'];
        stops.push_back({point.x + noise * offset(gen), point.y + noise * offset(gen)});
    }
    if (stops.size() < 2) return {};
    std::vector<vime_point> points;
    for (size_t i = 1; i < stops.size(); ++i) {
        auto a = stops[i-1], b = stops[i];
        auto prev = i > 1 ? stops[i-2] : a;
        auto next = i+1 < stops.size() ? stops[i+1] : b;
        int count = std::max(2, int(std::hypot(a.x-b.x, a.y-b.y)*10));
        for (int j = 0; j < count; ++j) {
            float t = float(j)/count;
            auto smooth = [&](float p, float q, float r, float s) {
                const float base = q + (r-q)*t*t*(3-2*t);
                return base + t*(1-t)*((1-t)*(r-p)-t*(s-q))*.5f + noise*.035f*offset(gen);
            };
            points.push_back({smooth(prev.x,a.x,b.x,next.x), smooth(prev.y,a.y,b.y,next.y)});
        }
    }
    points.push_back(stops.back());
    return points;
}

static std::vector<vime_point> looped_trace(const Layout &layout, std::string_view word) {
    std::vector<vime_point> stops;
    for (size_t i = 0; i < word.size(); ++i) {
        const auto c = layout[word[i] - 'a'];
        if (i && word[i] == word[i - 1]) {
            constexpr float d = 0.25f;
            stops.push_back({c.x + d, c.y + d});
            stops.push_back({c.x + d, c.y - d});
            stops.push_back({c.x - d, c.y - d});
            stops.push_back({c.x - d, c.y + d});
        } else {
            stops.push_back(c);
        }
    }
    std::vector<vime_point> points;
    for (size_t i = 1; i < stops.size(); ++i) {
        const auto a = stops[i - 1], b = stops[i];
        const int count = std::max(4, int(std::hypot(a.x - b.x, a.y - b.y) * 10));
        for (int j = 0; j < count; ++j) {
            const float t = float(j) / count;
            points.push_back({a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t});
        }
    }
    if (!stops.empty()) points.push_back(stops.back());
    return points;
}

static int rank(vime_session *session, std::string_view word, const std::vector<vime_point> &trace,
                const vime_point *keys = nullptr) {
    if (vime_glide(session, trace.data(), trace.size(), keys) != VIME_OK) return 0;
    for (uint32_t i = 0; i < vime_candidate_count(session); ++i) {
        vime_candidate c{};
        if (vime_candidate_at(session, i, &c) != VIME_OK) return 0;
        if (c.text == word) return int(i + 1);
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    vime_dictionary *dict;
    vime_session *s;
    if (vime_dictionary_map(argv[1], &dict) != VIME_OK ||
        vime_session_create(dict, VIME_ENGLISH, &s) != VIME_OK) return 2;
    vime_dictionary_close(dict);
    auto centres = keyboard();
    std::mt19937 gen(42);
    std::vector<std::string> words{"hello","world","don't","good","is","us"};
    if (argc > 2) for (auto word : {"the","thanks","keyboard","tomorrow","people","looks","this","glide",
           "typing","has","were","been","getting","in","it","on","at","to","of","an","as","if",
           "am","be","we","my","up","or"}) words.push_back(word);
    int failures = 0;
    for (const auto &word : words) {
        if (rank(s, word, trace(centres, word, 0, gen)) != 1) {
            std::cerr << "Missed ideal " << word << '\n';
            ++failures;
        }
    }
    auto mirror = centres;
    for (auto &p : mirror) p.x = 9-p.x;
    if (rank(s, "hello", trace(mirror, "hello", 0, gen), mirror.data()) != 1) ++failures;
    std::cout << "Ideal " << words.size()+1-failures << "/" << words.size()+1 << '\n';
    if (argc > 2) {
        std::ifstream stream(argv[2]);
        std::string word;
        int cost;
        std::vector<std::string> terms;
        std::vector<double> weights;
        while (terms.size() < 5000 && stream >> word >> cost) {
            terms.push_back(word);
            weights.push_back(std::pow(10., -cost/100.));
        }
        if (terms.size() != 5000) return 2;
        std::discrete_distribution<size_t> pick(weights.begin(), weights.end());
        size_t top1 = 0, top3 = 0;
        const auto start = std::chrono::steady_clock::now();
        for (size_t trial=0; trial<400; ++trial) {
            const auto &target = terms[pick(gen)];
            auto pos = rank(s, target, trace(centres, target, .22f, gen));
            top1 += pos == 1;
            top3 += pos > 0 && pos <= 3;
        }
        auto elapsed = std::chrono::steady_clock::now()-start;
        std::cout << "Noisy top1=" << top1 << "/400 top3=" << top3 << "/400 "
                  << std::chrono::duration<double, std::milli>(elapsed).count()/400 << " ms/trace\n";
        failures += top1 < 340 || top3 < 380;
        if (rank(s, "Kierkegaard", trace(centres, "Kierkegaard", 0, gen)) != 1) {
            std::cerr << "Missed ideal Kierkegaard\n";
            ++failures;
        }
        if (rank(s, "Kierkegaard", trace(centres, "keyboard", 0, gen)) != 0) {
            std::cerr << "Rare capitalized Kierkegaard leaked into keyboard alternatives\n";
            ++failures;
        }
        {
            const auto pool_tr = looped_trace(centres, "pool");
            const int r_pool = rank(s, "pool", pool_tr), r_poll = rank(s, "poll", pool_tr);
            if (r_pool != 1 || (r_poll && r_pool >= r_poll)) {
                std::cerr << "Looped pool failed: pool=" << r_pool << " poll=" << r_poll << '\n';
                ++failures;
            }
            const auto poll_tr = looped_trace(centres, "poll");
            const int p_poll = rank(s, "poll", poll_tr), p_pool = rank(s, "pool", poll_tr);
            if (p_poll != 1 || (p_pool && p_poll >= p_pool)) {
                std::cerr << "Looped poll failed: poll=" << p_poll << " pool=" << p_pool << '\n';
                ++failures;
            }
        }
    }
    vime_session_destroy(s);
    return failures != 0;
}
