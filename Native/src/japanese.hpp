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

struct JapaneseChoice {
    std::string text;
    std::string reading;
    uint32_t flags;
    uint32_t cost;
    size_t rank;
};
inline bool japanese_digit(char32_t c) {
    return (c >= U'0' && c <= U'9') || (c >= U'０' && c <= U'９');
}
std::vector<std::string> number_forms(std::u32string_view keys);
bool valid_date(uint32_t date);
std::vector<JapaneseChoice> supplemental(const Dictionary &dict, const KanaInput &input,
                                         uint32_t options, uint32_t date);
bool transcribe(KanaInput &input, bool romaji);
} // namespace vime
