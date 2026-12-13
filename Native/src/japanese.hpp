#pragma once
#include "dictionary.hpp"

namespace vime {
struct KanaInput {
    std::u32string keys;
    std::u32string kana;
    std::string display;
    // Index 0 is the empty path. A zero inside a sequence means cutting
    // there would split one romaji unit, e.g. between き and ょ in kyo.
    std::vector<uint32_t> ends{0};
};

bool transcribe(KanaInput &input, bool romaji);
std::string encode(std::u32string_view text);
} // namespace vime
