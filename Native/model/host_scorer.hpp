#pragma once
#include "rank.hpp"
#include <vime/scorer.h>
#include <algorithm>
#include <cmath>
#include <memory>

namespace vime {
// Owned by one worker. Reuse the tokenizer and inference cache within one
// field. Switching languages releases the previous model before opening one.
class HostScorer {
    std::unique_ptr<vime_scorer, decltype(&vime_scorer_close)> model{nullptr, vime_scorer_close};
    uint32_t language = 0;
public:
    void release() {
        model.reset();
        language = 0;
    }
    void reset() {
        if (model) vime_scorer_reset(model.get());
    }
    std::vector<int32_t> score(const std::string &directory, const RankInput &job, const std::string &context) {
        if (job.candidates.size() < 2 || job.candidates.size() > 8 ||
            (job.language != VIME_ZH && job.language != VIME_JA)) return {};
        if (language != job.language) {
            release();
            const bool ja = job.language == VIME_JA;
            auto file = directory + (ja ? "/TinyJapaneseV6" : "/TinyChineseV2")
                + "KVBatchV4FP32KVINT8.mlmodelc/model.vimeml";
            auto tokens = directory + (ja ? "/VimeJapaneseTokenizerV6.model" : "/VimeChineseTokenizerV1.model");
            vime_scorer *raw = nullptr;
            if (vime_scorer_open(job.language, file.c_str(), tokens.c_str(), &raw) != VIME_OK) return {};
            model.reset(raw);
            language = job.language;
        }
        std::vector<const char *> items;
        for (auto &text : job.candidates) items.push_back(text.c_str());
        std::vector<float> values(items.size());
        if (vime_scorer_score(model.get(), context.c_str(), job.reading.c_str(), items.data(),
                              uint32_t(items.size()), values.data()) != VIME_OK) return {};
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
