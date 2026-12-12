#pragma once

#include "vime/vime.h"
#include <compare>
#include <map>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace vime {

constexpr size_t max_input = 128;
constexpr size_t max_reading = 64;
constexpr size_t max_bytes = 16 * 1024 * 1024;
constexpr uint32_t max_words = 100000;

bool decode(std::string_view bytes, std::u32string &out);
bool is_key(uint32_t language, char32_t key);
uint32_t checksum(std::span<const uint8_t> data);

struct Word {
    std::string reading;
    std::string text;
    uint32_t cost;
    // Bit k marks a syllable break k keys from the end of this word.
    uint64_t breaks;
};

struct Node {
    std::map<char32_t, uint32_t> children;
    std::vector<Word> words;
};

// Reverse lookup lets each new key extend only the paths ending at this key.
struct Dictionary {
    std::vector<Node> nodes{2};
    bool load(std::span<const uint8_t> data);
};

struct Entry {
    uint32_t language;
    std::string reading;
    std::string text;
    uint32_t cost;
    auto operator<=>(const Entry &) const = default;
};

bool validate(const Entry &entry, std::u32string &keys, uint64_t &breaks);
} // namespace vime
