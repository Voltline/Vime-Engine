#pragma once
#include "dictionary.hpp"

namespace vime {
bool chinese_layout(uint32_t language);
std::string convert(const Dictionary &dict, std::string_view text, uint32_t script);
std::string retype(const Dictionary &dict, uint32_t language, std::string_view text, bool reading = false);
struct Correction {
    Word word;
    uint32_t penalty;
};
std::vector<Correction> fuzzy(const Dictionary &dict, std::string_view input);
std::vector<Correction> corrections(const Dictionary &dict, std::string_view input);
} // namespace vime
