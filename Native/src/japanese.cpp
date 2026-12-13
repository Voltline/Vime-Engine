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
} // namespace vime
