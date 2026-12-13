#include <vime/scorer.h>
#include <cmath>
#include <cstdlib>
#include <iostream>
#include <string>

#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)

static void exercise(const std::string &root, uint32_t language) {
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

int main(int argc, char **argv) {
    CHECK(argc == 2);
    exercise(argv[1], VIME_ZH);
    exercise(argv[1], VIME_JA);
}
