#pragma once
#include "vime/vime.h"
#include <algorithm>
#include <compare>
#include <functional>
#include <memory>
#include <span>
#include <string>
#include <string_view>
#include <tuple>
#include <vector>

namespace vime {

constexpr size_t max_input = 128;
constexpr size_t max_reading = 64;
constexpr size_t max_bytes = 256 * 1024 * 1024;
constexpr uint32_t max_words = 4'000'000;
constexpr uint32_t format_version = 3;
constexpr uint32_t max_classes = 4096;
constexpr std::string_view language_names[] = {
    "", "zh", "ja", "nineKey", "shuangpin", "bopomofo", "cangjie", "quick", "wubi", "jyutping",
    "s2t", "t2s", "tw", "twvar", "hk", "latin", "initials", "romaji", "jpinyin", "emoji", "jaNext",
    "korean", "cheonjiin", "koNoun", "english", "spCode"
};

enum AuxiliaryIndex : uint32_t { s2t = 10, t2s, tw, twvar, hk, latin, initials, jpinyin = 18, emoji, ja_next, ko_noun = 23, sp_code = 25 };
static_assert(language_names[VIME_KOREAN] == "korean");
static_assert(language_names[VIME_ROMAJI] == "romaji");
static_assert(language_names[latin] == "latin");

std::string encode(std::u32string_view text);
bool decode(std::string_view bytes, std::u32string &out);
bool is_key(uint32_t language, char32_t key);
inline bool tone_key(char key) {
    return (key >= '1' && key <= '6') || key == 'v' || key == 'x' || key == 'q';
}
// Consume a digit or one of the single/doubled tone letters.
char take_tone(std::string_view &keys);
bool separator(uint32_t language, char32_t key);
uint32_t checksum(std::span<const uint8_t> data);

struct Suggestion {
    std::string text, reading;
    uint32_t cost, flags;
};

struct Word {
    uint32_t language;
    std::string_view key;
    std::string_view reading;
    std::string_view text;
    uint32_t cost;
    uint64_t breaks;

    // Japanese words store two grammar class IDs instead of a boundary mask.
    bool inflected() const { return language == VIME_JA || language == ja_next; }
    uint32_t left() const { return inflected() ? uint32_t(breaks) : 0; }
    uint32_t right() const { return inflected() ? uint32_t(breaks >> 32) : 0; }
};

struct Entry {
    uint32_t language;
    std::string key;
    std::string reading;
    std::string text;
    uint32_t cost;
    uint64_t breaks;

    auto operator<=>(const Entry &) const = default;
    bool prepare(std::string_view spelling);
};

// All views point into a validated immutable image. No pointer, native-size
// integer or compiler-dependent struct layout is stored on disk.
struct Shuangpin;
class Dictionary {
    std::shared_ptr<const Shuangpin> scheme;
    std::shared_ptr<const uint8_t> storage;
    uint32_t count = 0;
    const uint8_t *offsets = nullptr;
    const uint8_t *reverse = nullptr;
    const uint8_t *records = nullptr;
    const uint8_t *connections = nullptr;
    uint32_t classes = 0;
    size_t record_bytes = 0;
    bool cached = false;

    static bool valid_record(const Word &word, std::u32string &decoded);
    bool header(std::span<const uint8_t> bytes);
    bool matrix(size_t end);

    Word at(uint32_t i, bool surface) const;
    bool validate(std::span<const uint8_t> bytes);
public:
    bool select_scheme(std::string_view name);
    bool uses_scheme() const { return bool(scheme); }
    std::string encode_reading(std::string_view reading) const;
    using Visitor = std::function<bool(const Word &)>;
    void lookup_pairs(std::string_view keys, const Visitor &visit) const;
    void lookup_jyutping(std::string_view keys, const Visitor &visit) const;
    template<class F>
    void lookup_keys(uint32_t language, std::string_view keys, F visit) const {
        if (language == VIME_SHUANGPIN && scheme) lookup_pairs(keys, visit);
        else if (language == VIME_JYUTPING && keys.find_first_of("vxq123456") != keys.npos)
            lookup_jyutping(keys, visit);
        else lookup(language, keys, false, false, visit);
    }
    bool load(std::span<const uint8_t> data);
    bool map_file(const char *file, const char *cache_directory = nullptr);
    uint32_t transition(uint32_t right, uint32_t left) const {
        if (right >= classes || left >= classes) return 0;
        const auto *cell = connections + 2 * (right * classes + left);
        return uint32_t(cell[0]) | (uint32_t(cell[1]) << 8);
    }
    template<class F>
    void lookup(uint32_t language, std::string_view query, bool surface, bool prefix, F visit) const {
        auto value = [surface](const Word &word) { return surface ? word.text : word.key; };
        uint32_t lo = 0, hi = count;
        while (lo < hi) {
            const uint32_t mid = lo + (hi - lo) / 2;
            const Word word = at(mid, surface);
            if (word.language < language || (word.language == language && value(word) < query)) lo = mid + 1;
            else hi = mid;
        }
        for (; lo < count; ++lo) {
            const Word word = at(lo, surface);
            if (word.language != language || !(prefix ? value(word).starts_with(query) : value(word) == query))
                break;
            if (cached) {
                std::u32string decoded;
                if (!valid_record(word, decoded)) break;
            }
            if (!visit(word)) break;
        }
    }
};
} // namespace vime
