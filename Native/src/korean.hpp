#pragma once
#include "dictionary.hpp"

namespace vime {
struct Suggestion {
    std::string text, reading;
    uint32_t cost, flags;
};

struct Hangul {
    struct Stroke { char32_t key; uint32_t taps; };
    std::vector<Stroke> strokes;
    bool cycling = false;
    bool active = false;
    std::u32string syllables;
    std::vector<size_t> starts;
    void erase(bool pad);
    std::string display;
    uint32_t count() const;
    bool append(char32_t key, bool pad, uint32_t elapsed);
    std::vector<Suggestion> compose(const Dictionary &dictionary, bool pad);
};
} // namespace vime
