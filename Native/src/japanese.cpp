#include "japanese.hpp"
#include <unordered_map>

namespace vime {
std::string encode(std::u32string_view text) {
    std::string bytes;
    for (auto c : text) {
        if (c < 128) {
            bytes += char(c);
            continue;
        }
        int extra = c < 0x800 ? 1 : c < 0x10000 ? 2 : 3;
        bytes += char((extra == 1 ? 0xc0 : extra == 2 ? 0xe0 : 0xf0) | (c >> (extra * 6)));
        while (extra--) bytes += char(0x80 | ((c >> (extra * 6)) & 0x3f));
    }
    return bytes;
}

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
        if (is_key(VIME_JA, c)) {
            if (c >= U'ァ' && c <= U'ヶ') c -= 0x60;
            emit({&c, 1}, ++i);
            continue;
        }
        if ((c >= U'0' && c <= U'9') || (c >= U'A' && c <= U'Z')) {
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

static std::string date_text(uint32_t date, int delta) {
    int year = int(date / 10000), month = int(date / 100 % 100), day = int(date % 100) + delta;
    if (day > month_length(year, month)) {
        day = 1;
        if (++month > 12) { ++year; month = 1; }
    } else if (!day) {
        if (!--month) { --year; month = 12; }
        day = month_length(year, month);
    }
    return std::to_string(year) + "年" + std::to_string(month) + "月" + std::to_string(day) + "日";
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
    }
    if (date && (reading == "きょう" || reading == "あした" || reading == "きのう")) {
        const int delta = reading == "きのう" ? -1 : reading == "あした" ? 1 : 0;
        result.push_back({date_text(date, delta), reading, VIME_CALENDAR, 5000, 2});
    }
    if (original.find_first_not_of("0123456789") == original.npos) {
        std::u32string wide, numerals;
        for (auto c : input.keys) {
            wide += c + 0xfee0;
            numerals += U"〇一二三四五六七八九"[c - U'0'];
        }
        result.push_back({original, original, VIME_LITERAL, 0, 0});
        result.push_back({encode(wide), original, VIME_LITERAL, 1, 1});
        result.push_back({encode(numerals), original, VIME_LITERAL, 2, 2});
    } else {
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
