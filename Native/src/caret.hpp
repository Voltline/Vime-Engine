#pragma once
#include "dictionary.hpp"

namespace vime {
// Input is already validated UTF-8. No allocation in the public getter.
inline uint32_t utf16_length(std::string_view value) {
    uint32_t count = 0;
    for (unsigned char c : value) {
        if ((c & 0xc0) != 0x80) count += c >= 0xf0 ? 2 : 1;
    }
    return count;
}

// An explicit separator is an input key. A space added by the renderer
// belongs to neither syllable: both edges address the same raw boundary.
struct Caret {
    struct Stop { uint32_t first, last; };
    std::vector<Stop> stops;
    std::string prefix, display;
    size_t index = 0;
    uint32_t offset = 0;

    explicit Caret(std::string selected) : prefix(std::move(selected)), display(prefix) {
        auto first = utf16_length(prefix);
        stops.push_back({first, first});
    }

    void separate() {
        display += ' ';
        ++stops.back().last;
    }

    void literal(std::string_view scalar) {
        display += scalar;
        auto end = stops.back().last + utf16_length(scalar);
        stops.push_back({end, end});
    }

    void syllable(std::string_view ascii, size_t keys, bool dual) {
        const auto start = stops.back().last;
        display += ascii;
        if (dual && keys == 2 && ascii.size() > 1) {
            // The first key spells the initial, the second the entire final.
            const bool digraph = ascii.starts_with("zh") || ascii.starts_with("ch") || ascii.starts_with("sh");
            const auto middle = start + (digraph ? 2u : 1u);
            const auto end = start + uint32_t(ascii.size());
            stops.push_back({middle, middle});
            stops.push_back({end, end});
            return;
        }
        for (size_t i = 1; i <= keys; ++i) {
            const auto pos = start + uint32_t((ascii.size() * i + keys / 2) / keys);
            stops.push_back({pos, pos});
        }
    }

    void place(size_t i) {
        index = i;
        offset = stops[i].first;
    }

    size_t nearest(uint32_t &requested) const {
        requested = std::clamp(requested, stops.front().first, stops.back().last);
        if (requested == stops.back().last) return stops.size() - 1;
        auto it = std::lower_bound(stops.begin(), stops.end(), requested,
            [](Stop stop, uint32_t x) { return stop.last < x; });
        if (requested < it->first) {
            const auto earlier = (it - 1)->last;
            const auto left = requested - earlier, right = it->first - requested;
            // Break ties in the direction of travel for single-unit scrubbing.
            if (left < right || (left == right && requested < offset)) {
                requested = earlier;
                --it;
            } else requested = it->first;
        }
        return size_t(it - stops.begin());
    }
};
} // namespace vime
