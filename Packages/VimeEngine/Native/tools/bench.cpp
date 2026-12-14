#include <vime/vime.h>
#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <string_view>
#include <iostream>
#include <string>
#include <vector>

using Clock = std::chrono::steady_clock;

static void check(vime_status status) {
    if (status != VIME_OK) std::exit(1);
}

static void run(vime_dictionary *dictionary, const std::string &input, uint32_t layout, int rounds) {
    vime_session *session;
    check(vime_session_create(dictionary, layout, &session));
    std::vector<double> samples;
    for (int i = 0; i < rounds + 100; ++i) {
        vime_reset(session);
        for (char key : input) {
            auto start = Clock::now();
            check(vime_type(session, &key, 1));
            if (vime_candidate_count(session)) {
                vime_candidate top;
                check(vime_candidate_at(session, 0, &top));
            }
            auto elapsed = Clock::now() - start;
            if (i >= 100) samples.push_back(std::chrono::duration<double, std::micro>(elapsed).count());
        }
    }
    std::sort(samples.begin(), samples.end());
    std::cout << input.size() << " keys, " << samples.size() << " samples (us/key)"
              << " p50=" << samples[samples.size()/2]
              << " p95=" << samples[samples.size()*95/100]
              << " p99=" << samples[samples.size()*99/100] << '\n';
    vime_session_destroy(session);
}

int main(int argc, char **argv) {
    if (argc == 4 && std::string_view(argv[2]) == "--startup") {
        for (int i = 0; i <= 10; ++i) {
            auto start = Clock::now();
            vime_dictionary *d;
            check(vime_dictionary_map_cached(argv[1], argv[3], &d));
            auto mapped = Clock::now();
            vime_session *s;
            check(vime_session_create(d, VIME_ZH, &s));
            check(vime_type(s, "nihao", 5));
            vime_candidate c;
            check(vime_candidate_at(s, 0, &c));
            const auto elapsed = Clock::now() - start;
            using Micros = std::chrono::duration<double, std::micro>;
            std::cout << i << " map_us=" << Micros(mapped - start).count()
                      << " first_choice_us=" << Micros(elapsed).count() << '\n';
            vime_session_destroy(s);
            vime_dictionary_close(d);
        }
        return 0;
    }
    if (argc != 2 && argc != 3) return 2;
    vime_dictionary *dictionary;
    check(vime_dictionary_map(argv[1], &dictionary));
    if (argc == 3 && std::string_view(argv[2]) == "romaji") {
        run(dictionary, "konnichiha", VIME_ROMAJI, 1000);
        run(dictionary, "watashihagakkouniikimasukyouhatenkigayokattadesu", VIME_ROMAJI, 1000);
    } else {
        run(dictionary, "nihao", VIME_ZH, 1000);
        run(dictionary, "nihaoshijienihaoshijienihaoshijienihaoshijie", VIME_ZH, 1000);
    }
    vime_dictionary_close(dictionary);
}
