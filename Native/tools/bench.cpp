#include <vime/vime.h>
#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

using Clock = std::chrono::steady_clock;

static void check(vime_status status) {
    if (status != VIME_OK) std::exit(1);
}

static void run(vime_dictionary *dictionary, const std::string &input) {
    vime_session *session;
    check(vime_session_create(dictionary, VIME_ZH, &session));
    std::vector<double> samples;
    for (int i = 0; i < 1100; ++i) {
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
    if (argc != 2) return 2;
    std::ifstream file(argv[1], std::ios::binary);
    std::vector<uint8_t> bytes(std::istreambuf_iterator<char>{file}, {});
    vime_dictionary *dictionary;
    check(vime_dictionary_open(bytes.data(), bytes.size(), &dictionary));
    run(dictionary, "nihao");
    run(dictionary, "nihaoshijienihaoshijienihaoshijienihaoshijie");
    vime_dictionary_close(dictionary);
}
