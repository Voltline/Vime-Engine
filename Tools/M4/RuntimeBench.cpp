// Build this client with the old and new Android runtime on the same ARM64 host.
// Diff stdout for exact scores. Timings are printed separately on stderr.
#include "VimeMLRuntime.h"
#include <algorithm>
#include <array>
#include <chrono>
#include <cstdio>
#include <vector>

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    auto *model = vimeml_load(argv[1]);
    if (!model) return 3;
    int32_t kv[] = {384, 384, 64, 64, 1};
    std::vector<float> empty(9 * 384);
    for (const auto [batch, length, common] : {std::array<int,3>{2, 3, 1},
                                              {16, 4, 1}, {16, 12, 8}, {16, 12, 0}}) {
        int32_t stride[] = {length, 1};
        std::vector<int32_t> ids(batch * length), targets(ids.size());
        std::vector<float> scores(ids.size());
        for (int m = 0; m < batch * length; ++m) {
            ids[m] = 10 + (m % length < common ? m % length : m);
            targets[m] = 300 + m;
        }
        std::vector<double> times;
        for (int i = 0; i < 13; ++i) {
            auto start = std::chrono::steady_clock::now();
            if (vimeml_score(model, batch, length, ids.data(), stride, targets.data(), stride,
                             0, 1, empty.data(), kv, empty.data(), kv, scores.data())) return 4;
            auto elapsed = std::chrono::steady_clock::now() - start;
            if (i > 1) times.push_back(std::chrono::duration<double, std::milli>(elapsed).count());
        }
        for (auto value : scores) std::printf("%a\n", value);
        std::sort(times.begin(), times.end());
        std::fprintf(stderr, "B=%d T=%d common=%d median_ms=%.3f\n",
                     batch, length, common, times[times.size()/2]);
    }
    vimeml_free(model);
}
