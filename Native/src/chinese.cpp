#include "chinese.hpp"
#include <optional>

namespace vime {
bool chinese_layout(uint32_t language) {
    return language == VIME_ZH || (language >= VIME_NINE_KEY && language <= VIME_JYUTPING);
}

// Positions are byte offsets of complete Unicode scalars in validated text.
static std::vector<size_t> boundaries(std::string_view text) {
    std::vector<size_t> offsets;
    for (size_t i = 0; i < text.size(); ++i)
        if ((static_cast<unsigned char>(text[i]) & 0xc0) != 0x80) offsets.push_back(i);
    offsets.push_back(text.size());
    return offsets;
}

static std::string replace_longest(const Dictionary &dict, std::string_view text, uint32_t table) {
    const auto offsets = boundaries(text);
    std::string output;
    for (size_t i = 0; i + 1 < offsets.size();) {
        size_t matched = i;
        std::string_view replacement;
        for (size_t end = i + 1; end < offsets.size() && end - i <= max_reading; ++end) {
            const auto prefix = text.substr(offsets[i], offsets[end] - offsets[i]);
            bool longer = false;
            dict.lookup(table, prefix, false, true, [&](const Word &entry) {
                if (prefix == entry.key) {
                    matched = end;
                    replacement = entry.text;
                    return true;
                }
                longer = true;
                return false;
            });
            if (!longer) break;
        }
        if (matched == i) {
            output.append(text.substr(offsets[i], offsets[i + 1] - offsets[i]));
            ++i;
        } else {
            output.append(replacement);
            i = matched;
        }
    }
    return output;
}

std::string convert(const Dictionary &dict, std::string_view text, uint32_t script) {
    if (script == VIME_ORIGINAL) return std::string(text);
    if (script == VIME_SIMPLIFIED) return replace_longest(dict, text, t2s);
    auto result = replace_longest(dict, text, s2t);
    if (script == VIME_TAIWAN)
        return replace_longest(dict, replace_longest(dict, result, tw), twvar);
    if (script == VIME_HONG_KONG) return replace_longest(dict, result, hk);
    return result;
}

std::string retype(const Dictionary &dict, uint32_t language, std::string_view text) {
    std::u32string symbols;
    if (text.empty() || text.size() > 4 * max_input || !decode(text, symbols) ||
        symbols.size() > max_input) return {};
    const auto offsets = boundaries(text);
    struct Match { uint64_t cost; std::string keys; };
    std::vector<std::optional<Match>> best(offsets.size());
    best[0] = Match{0, {}};
    for (size_t i = 0; i + 1 < offsets.size(); ++i) {
        if (!best[i]) continue;
        for (size_t j = i + 1; j < offsets.size(); ++j) {
            const auto prefix = text.substr(offsets[i], offsets[j] - offsets[i]);
            bool longer = false;
            dict.lookup(language, prefix, true, true, [&](const Word &word) {
                if (word.text != prefix) {
                    longer = true;
                    return false;
                }
                const auto cost = best[i]->cost + word.cost;
                if (!best[j] || best[j]->cost > cost) {
                    auto keys = best[i]->keys;
                    keys += word.key;
                    best[j] = Match{cost, std::move(keys)};
                }
                return true;
            });
            if (!longer) break;
        }
    }
    return best.back() ? best.back()->keys : std::string{};
}

std::vector<Correction> corrections(const Dictionary &dict, std::string_view input) {
    // Search one edit away only. Keep the original span even when the corrected
    // spelling has a different length. Exact candidates compete separately.
    std::vector<Correction> result;
    if (input.size() < 3 || input.size() > 14 || input.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != input.npos)
        return result;
    const std::string original(input);
    auto probe = [&](const std::string &key, uint32_t penalty) {
        if (key == input) return;
        int count = 0;
        dict.lookup(VIME_ZH, key, false, false, [&](const Word &word) {
            result.push_back({word, penalty});
            return ++count < 3;
        });
    };
    static constexpr std::string_view rows[]{"qwertyuiop", "asdfghjkl", "zxcvbnm"};
    for (size_t i = 0; i <= input.size(); ++i) {
        if (i < input.size()) {
            probe(std::string(original).erase(i, 1), 4200);
            if (i + 1 < input.size()) {
                auto key = original;
                std::swap(key[i], key[i + 1]);
                probe(key, 2000);
            }
            for (auto row : rows) {
                const auto pos = row.find(input[i]);
                if (pos == row.npos) continue;
                for (auto adjacent : {pos - 1, pos + 1}) {
                    if (adjacent >= row.size()) continue;
                    auto key = original;
                    key[i] = row[adjacent];
                    probe(key, 3200);
                }
            }
        }
        for (char c = 'a'; c <= 'z'; ++c) probe(std::string(original).insert(i, 1, c), 3800);
    }
    return result;
}
} // namespace vime
