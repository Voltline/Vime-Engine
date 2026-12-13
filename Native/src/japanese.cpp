#include "japanese.hpp"
#include <cstdio>
#include <unordered_map>

namespace vime {
namespace {
using Map = std::unordered_map<std::u32string, std::u32string>;
Map spellings() {
    Map result;
    auto row = [&](std::u32string stem, std::u32string_view kana, std::u32string_view vowels = U"aiueo") {
        for (size_t i = 0; i < vowels.size(); ++i)
            if (kana[i] != U' ') result[stem + vowels[i]] = kana[i];
    };
    row(U"", U"あいうえお");
    row(U"k", U"かきくけこ"); row(U"g", U"がぎぐげご");
    row(U"s", U"さしすせそ"); row(U"z", U"ざじずぜぞ");
    row(U"t", U"たちつてと"); row(U"d", U"だぢづでど");
    row(U"n", U"なにぬねの"); row(U"h", U"はひふへほ");
    row(U"b", U"ばびぶべぼ"); row(U"p", U"ぱぴぷぺぽ");
    row(U"m", U"まみむめも"); row(U"y", U"や ゆよ", U"aiuo");
    row(U"r", U"らりるれろ"); row(U"w", U"わ   を");
    row(U"c", U"かしくせこ");
    for (std::u32string prefix : {U"x", U"l"}) {
        row(prefix, U"ぁぃぅぇぉ");
        row(prefix + U"y", U"ゃゅょ", U"auo");
        row(prefix + U"k", U"ゕゖ", U"ae");
        result[prefix + U"tu"] = result[prefix + U"tsu"] = U"っ";
        result[prefix + U"wa"] = U"ゎ";
    }
    auto group = [&](std::u32string stem, char32_t first,
                     std::u32string_view suffixes = U"ゃぃゅぇょ") {
        for (size_t i = 0; i < 5; ++i) {
            auto &item = result[stem + U"aiueo"[i]];
            item = first;
            if (suffixes[i] != U' ') item += suffixes[i];
        }
    };
    for (auto c : std::u32string_view(U"kgsztdnhbpmr")) {
        std::u32string stem(1, c);
        group(stem + U"y", result.at(stem + U'i')[0]);
    }
    group(U"ch", U'ち', U"ゃ ゅぇょ"); group(U"cy", U'ち');
    group(U"sh", U'し', U"ゃ ゅぇょ"); group(U"j", U'じ', U"ゃ ゅぇょ");
    group(U"jy", U'じ'); group(U"f", U'ふ', U"ぁぃ ぇぉ");
    group(U"v", U'ゔ', U"ぁぃ ぇぉ"); group(U"ts", U'つ', U"ぁぃ ぇぉ");
    group(U"th", U'て'); group(U"dh", U'で'); group(U"wh", U'う', U"ぁぃ ぇぉ");
    group(U"tw", U'と', U"ぁぃぅぇぉ"); group(U"dw", U'ど', U"ぁぃぅぇぉ");
    group(U"kw", U'く', U"ぁぃぅぇぉ"); group(U"gw", U'ぐ', U"ぁぃぅぇぉ");
    result[U"wi"] = U"うぃ"; result[U"we"] = U"うぇ"; result[U"ye"] = U"いぇ";
    result[U"-"] = U"ー"; result[U"xn"] = U"ん";
    return result;
}
} // namespace

bool transcribe(KanaInput &input, bool romaji) {
    static const auto table = spellings();
    const std::u32string_view keys(input.keys);
    constexpr std::u32string_view vowels = U"aiueoy";
    auto emit = [&](std::u32string_view kana, size_t end) {
        input.kana.append(kana);
        input.ends.resize(input.kana.size() + 1);
        input.ends.back() = uint32_t(end);
    };
    bool pending_n = false;
    for (size_t i = 0; i < keys.size();) {
        char32_t c = keys[i];
        if (c == U'－' || c == U'‐' || (!romaji && c == U'-')) c = U'ー';
        if (is_key(VIME_JA, c)) {
            if (c >= U'ァ' && c <= U'ヶ') c -= 0x60;
            emit({&c, 1}, ++i);
            continue;
        }
        if (japanese_digit(c) || (c >= U'A' && c <= U'Z')) {
            emit({&c, 1}, ++i);
            continue;
        }
        if (!romaji || ((c < U'a' || c > U'z') && c != U'-')) return false;
        char32_t next = i + 1 < keys.size() ? keys[i + 1] : 0;
        if (c == U'n' && vowels.find(next) == vowels.npos) {
            pending_n = !next;
            // "nn" can become "n + na" on the next key. Reparse that suffix.
            if (next == U'\'' || (next == U'n' && (i + 2 == keys.size() ||
                vowels.find(keys[i + 2]) == vowels.npos))) ++i;
            emit(U"ん", ++i);
            continue;
        }
        if ((c == next && c != U'-' && vowels.find(c) == vowels.npos) ||
            (c == U't' && keys.substr(i, 3) == U"tch")) {
            emit(U"っ", ++i);
            continue;
        }
        size_t n = std::min<size_t>(4, keys.size() - i);
        while (n) {
            auto found = table.find(std::u32string(keys.substr(i, n)));
            if (found != table.end()) {
                i += n;
                emit(found->second, i);
                break;
            }
            --n;
        }
        if (!n) emit({&c, 1}, ++i);
    }
    input.display = encode(input.kana);
    if (pending_n) input.display.replace(input.display.size() - 3, 3, "n");
    return true;
}
static int month_length(int year, int month) {
    static constexpr int days[] = {0,31,28,31,30,31,30,31,31,30,31,30,31};
    const bool leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    return days[month] + (month == 2 && leap);
}

bool valid_date(uint32_t date) {
    const auto month = date / 100 % 100, day = date % 100;
    return date >= 10101 && date <= 99991231 && month >= 1 && month <= 12 &&
           day >= 1 && int(day) <= month_length(date / 10000, month);
}

static std::string date_text(uint32_t date, int delta, bool slash = false) {
    int year = int(date / 10000), month = int(date / 100 % 100), day = int(date % 100) + delta;
    if (day > month_length(year, month)) {
        day = 1;
        if (++month > 12) { ++year; month = 1; }
    } else if (!day) {
        if (!--month) { --year; month = 12; }
        day = month_length(year, month);
    }
    if (slash) {
        char buf[16];
        std::snprintf(buf, sizeof(buf), "%04d/%02d/%02d", year, month, day);
        return buf;
    }
    return std::to_string(year) + "年" + std::to_string(month) + "月" + std::to_string(day) + "日";
}

// Group by powers of ten thousand without parsing into a fixed-size integer.
std::vector<std::string> number_forms(std::u32string_view keys) {
    if (keys.empty() || keys.size() > 20 || !std::all_of(keys.begin(), keys.end(), japanese_digit))
        return {};
    std::u32string ordinary, formal, sequence;
    bool nonzero = false;
    for (size_t i = 0; i < keys.size(); ++i) {
        unsigned digit = keys[i] - (keys[i] >= U'０' ? U'０' : U'0');
        char32_t glyph = U"〇一二三四五六七八九"[digit];
        sequence += glyph;
        size_t power = keys.size() - i - 1, place = power % 4;
        if (digit) {
            nonzero = true;
            if (!place || digit != 1) ordinary += glyph;
            formal += U"零壱弐参四五六七八九"[digit];
            if (place) {
                ordinary += U"十百千"[place - 1];
                formal += U"拾百千"[place - 1];
            }
        }
        if (!place && power && nonzero) {
            ordinary += U"万億兆京"[power / 4 - 1];
            formal += U"萬億兆京"[power / 4 - 1];
            nonzero = false;
        }
    }
    if (sequence == U"〇") return {"〇", "零"};
    if (sequence.front() == U'〇') return {encode(sequence)};
    std::vector<std::string> forms{encode(ordinary)};
    if (sequence != ordinary) forms.push_back(encode(sequence));
    if (formal != ordinary && formal != sequence) forms.push_back(encode(formal));
    return forms;
}

static std::vector<std::string> unit_forms(std::u32string_view kana) {
    static const std::unordered_map<std::string_view, std::vector<std::string_view>> units{
        {"きろ", {"km", "kg"}}, {"きろめーとる", {"km"}}, {"めーとる", {"m"}},
        {"せんち", {"cm"}}, {"せんちめーとる", {"cm"}}, {"みり", {"mm", "mg", "mL"}},
        {"みりめーとる", {"mm"}}, {"へいほうめーとる", {"m²"}}, {"へいべい", {"m²"}},
        {"へいほうきろめーとる", {"km²"}}, {"りっぽうめーとる", {"m³"}}, {"りゅうべい", {"m³"}},
        {"へくたーる", {"ha"}}, {"ぐらむ", {"g"}}, {"きろぐらむ", {"kg"}}, {"みりぐらむ", {"mg"}},
        {"とん", {"t"}}, {"りっとる", {"L"}}, {"みりりっとる", {"mL"}}, {"しーしー", {"cc"}},
        {"えん", {"円", "¥", "￥"}}, {"どる", {"$"}}, {"ゆーろ", {"€"}}, {"ぽんど", {"£"}},
        {"うぉん", {"₩"}}, {"ぱーせんと", {"%", "％"}}, {"ど", {"℃", "°"}}, {"せっし", {"℃"}},
        {"かし", {"℉"}}, {"じそく", {"km/h"}}, {"へくとぱすかる", {"hPa"}}, {"ばいと", {"B"}},
        {"きろばいと", {"KB"}}, {"めがばいと", {"MB"}}, {"ぎがばいと", {"GB"}}, {"てらばいと", {"TB"}},
        {"へるつ", {"Hz"}}, {"きろへるつ", {"kHz"}}, {"めがへるつ", {"MHz"}}, {"ぎがへるつ", {"GHz"}},
        {"わっと", {"W"}}, {"きろわっと", {"kW"}}, {"ぼると", {"V"}}, {"あんぺあ", {"A"}},
        {"かろりー", {"cal"}}, {"きろかろりー", {"kcal"}}, {"でしべる", {"dB"}}
    };
    size_t first = 0;
    while (first < kana.size() && japanese_digit(kana[first])) ++first;
    if (first == kana.size() || kana.size() - first > 10) return {};
    auto found = units.find(encode(kana.substr(first)));
    if (found == units.end()) return {};
    auto prefix = encode(kana.substr(0, first));
    std::vector<std::string> results;
    for (auto suffix : found->second) results.push_back(prefix + std::string(suffix));
    return results;
}

std::vector<JapaneseChoice> supplemental(const Dictionary &dict, const KanaInput &input,
                                         uint32_t options, uint32_t date) {
    std::vector<JapaneseChoice> result;
    if (input.keys.empty()) return result;
    const auto reading = encode(input.kana);
    const auto original = encode(input.keys);
    if (options & VIME_PINYIN_KANJI && original.size() <= max_reading &&
        original.find_first_not_of("abcdefghijklmnopqrstuvwxyz") == original.npos) {
        bool whole = false;
        dict.lookup(VIME_JA, reading, false, false, [&](const Word &) { whole = true; return false; });
        bool strong = original.find_first_of("q") != original.npos;
        for (auto clue : {"xi", "xu", "zh", "lv", "nv", "uang", "iang", "iong"})
            strong |= original.find(clue) != original.npos;
        for (size_t i = 1; i < input.kana.size(); ++i) strong |= input.kana[i - 1] < 128;
        if (!whole) {
            for (auto pair : {"ia", "ie", "io", "ua", "ue", "uo"})
                strong |= original.find(pair) != original.npos;
        }
        if (strong || original.size() >= 6)
            dict.lookup(jpinyin, original, false, false, [&](const Word &word) {
                if (!strong && (word.text.size() < 6 || word.cost > 5600)) return true;
                result.push_back({std::string(word.text), std::string(word.reading),
                                  VIME_PINYIN_KANJI, word.cost, (strong ? 0 : 3) + result.size()});
                return result.size() < (strong ? 5 : 2);
            });
        // Pinyin kanji stem + romaji okurigana/particle suffix (e.g. xieku -> 書く, tushuguanno -> 図書館の).
        if (result.empty() && original.size() >= 3) {
            auto common_suffix = [](std::string_view s) {
                static constexpr std::string_view particles[] = {
                    "の", "は", "が", "を", "に", "で", "と", "も", "へ",
                    "から", "まで", "する", "した", "して", "な", "だ", "です", "ます"};
                for (auto p : particles) if (s == p) return true;
                return false;
            };
            for (size_t split = original.size() - 1; split >= 2 && result.size() < (strong ? 5u : 2u); --split) {
                auto prefix = original.substr(0, split);
                auto suffix = original.substr(split);
                KanaInput okuri;
                if (!decode(suffix, okuri.keys) || !transcribe(okuri, true) || okuri.kana.empty()) continue;
                bool pure_hira = std::all_of(okuri.kana.begin(), okuri.kana.end(), [](char32_t c) {
                    return (c >= U'ぁ' && c <= U'ゖ') || c == U'ー';
                });
                if (!pure_hira) continue;
                const auto suffix_hira = encode(okuri.kana);
                bool prefix_strong = prefix.find('q') != prefix.npos;
                for (auto clue : {"xi", "xu", "zh", "lv", "nv", "uang", "iang", "iong"})
                    prefix_strong |= prefix.find(clue) != prefix.npos;
                if (!whole) {
                    for (auto pair : {"ia", "ie", "io", "ua", "ue", "uo"})
                        prefix_strong |= prefix.find(pair) != prefix.npos;
                }
                if (!prefix_strong && !strong && prefix.size() < 4) continue;
                dict.lookup(jpinyin, prefix, false, false, [&](const Word &word) {
                    if (!prefix_strong && !strong && word.cost > 5600) return true;
                    const std::string surface = std::string(word.text) + suffix_hira;
                    const std::string combined_reading = std::string(word.reading) + suffix_hira;
                    bool accepted = word.text.size() >= 6 && common_suffix(suffix_hira);
                    if (!accepted) {
                        dict.lookup(VIME_JA, combined_reading, false, false, [&](const Word &ja_word) {
                            if (ja_word.text == surface) { accepted = true; return false; }
                            return true;
                        });
                    }
                    if (!accepted) return true;
                    if (std::any_of(result.begin(), result.end(), [&](const auto &r) { return r.text == surface; }))
                        return true;
                    result.push_back({surface, combined_reading, VIME_PINYIN_KANJI,
                                      word.cost + 100, ((prefix_strong || strong) ? 0 : 3) + result.size()});
                    return result.size() < ((prefix_strong || strong) ? 5u : 2u);
                });
            }
        }
    }
    if (date && (reading == "きょう" || reading == "あした" || reading == "きのう")) {
        const int delta = reading == "きのう" ? -1 : reading == "あした" ? 1 : 0;
        result.push_back({date_text(date, delta), reading, VIME_CALENDAR, 5000, 2});
        result.push_back({date_text(date, delta, true), reading, VIME_CALENDAR, 5001, 3});
    }
    if (std::all_of(input.keys.begin(), input.keys.end(), japanese_digit)) {
        std::u32string wide, narrow, numerals;
        for (auto c : input.keys) {
            auto digit = c - (c >= U'０' ? U'０' : U'0');
            narrow += U'0' + digit;
            wide += U'０' + digit;
            numerals += U"〇一二三四五六七八九"[digit];
        }
        auto append = [&](std::string value) {
            auto rank = result.size();
            result.push_back({std::move(value), original, VIME_LITERAL, uint32_t(rank), rank});
        };
        append(original);
        if (encode(wide) != original) append(encode(wide));
        if (encode(narrow) != original) append(encode(narrow));
        if (input.keys.size() <= 20) {
            append(encode(numerals));
            for (auto &form : number_forms(input.keys))
                if (form != encode(numerals)) append(std::move(form));
        }
    } else {
        size_t rank = 2;
        for (auto &unit : unit_forms(input.kana))
            result.push_back({std::move(unit), reading, VIME_LITERAL, 5000, rank++});
        std::u32string katakana(input.kana);
        for (auto &c : katakana) if (c >= U'ぁ' && c <= U'ゖ') c += 0x60;
        if (std::all_of(input.kana.begin(), input.kana.end(), [](auto c) { return c >= 128; })) {
            result.push_back({reading, reading, VIME_LITERAL, 14000, 6});
            result.push_back({encode(katakana), reading, VIME_LITERAL, 15000, 7});
        }
        if (options & VIME_MIXED_ENGLISH)
            result.push_back({original, original, VIME_LITERAL, 18000, 8});
    }
    return result;
}
} // namespace vime
