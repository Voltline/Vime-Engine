#pragma once
#include "dictionary.hpp"

namespace vime {
struct English {
    std::string prefix;
    bool literal_only = false;
    void type(std::string_view value);
    std::vector<Suggestion> complete(const Dictionary &dict) const;
    char touch(const Dictionary &dict, vime_point point, const vime_point *centres) const;
};
std::vector<Suggestion> glide(const Dictionary &dict, std::span<const vime_point> points,
                              const vime_point *centres);
} // namespace vime
