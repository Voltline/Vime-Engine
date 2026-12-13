#include "dictionary.hpp"
#include <cstring>
#include <cstdio>
#include <map>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

namespace vime {

char take_tone(std::string_view &keys) {
    if (keys.empty() || !tone_key(keys.front())) return 0;
    const char first = keys.front();
    keys.remove_prefix(1);
    if (first >= '1' && first <= '6') return first;
    char tone = first == 'v' ? '1' : first == 'x' ? '2' : '3';
    if (!keys.empty() && keys.front() == first) {
        tone += 3;
        keys.remove_prefix(1);
    }
    return tone;
}

void Dictionary::lookup_jyutping(std::string_view keys, const Visitor &visit) const {
    if (keys.empty() || keys.size() > max_reading || tone_key(keys.front())) return;
    // The index is toneless. Compare explicit tones with the syllables in
    // the reading and project each matched boundary back onto input keys.
    char plain[max_reading];
    size_t length = 0;
    for (char c : keys) if (!tone_key(c)) plain[length++] = c;
    lookup(VIME_JYUTPING, {plain, length}, false, false, [&](Word word) {
        auto rest = keys;
        auto reading = word.reading;
        word.breaks = 0;
        while (!reading.empty()) {
            auto end = reading.find(' ');
            auto part = reading.substr(0, end);
            if (part.size() < 2 || part.back() < '1' || part.back() > '6') return true;
            const auto syllable = part.substr(0, part.size() - 1);
            if (!rest.starts_with(syllable)) return true;
            rest.remove_prefix(syllable.size());
            if (auto tone = take_tone(rest); tone && tone != part.back()) return true;
            if (end == reading.npos) break;
            if (rest.empty()) return true;
            word.breaks |= uint64_t{1} << rest.size();
            reading.remove_prefix(end + 1);
        }
        if (!rest.empty()) return true;
        word.key = keys;
        return visit(word);
    });
}

// Both directions borrow strings from the mapped pack. Each session selects
// its own mapping, leaving other sessions on the same dictionary unchanged.
struct Shuangpin {
    std::map<std::string_view, std::vector<std::string_view>> syllables;
    std::map<std::string_view, std::string_view> keys;
};

bool Dictionary::select_scheme(std::string_view name) {
    if (name.empty()) {
        scheme.reset();
        return true;
    }
    auto index = std::make_shared<Shuangpin>();
    bool valid = true;
    lookup(sp_code, name, false, false, [&](const Word &word) {
        if (word.text.size() != 2 || word.text.find_first_not_of("abcdefghijklmnopqrstuvwxyz;") != word.text.npos ||
            word.reading.size() > 8 || word.reading.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != word.reading.npos ||
            !index->keys.emplace(word.reading, word.text).second || index->keys.size() > 1024) {
            valid = false;
            return false;
        }
        index->syllables[word.text].push_back(word.reading);
        return true;
    });
    if (!valid || index->keys.empty()) return false;
    scheme = std::move(index);
    return true;
}

std::string Dictionary::encode_reading(std::string_view reading) const {
    std::string result;
    while (!reading.empty()) {
        auto split = reading.find(' ');
        auto it = scheme->keys.find(reading.substr(0, split));
        if (it == scheme->keys.end()) return {};
        result += it->second;
        if (split == reading.npos) break;
        reading.remove_prefix(split + 1);
    }
    return result;
}

void Dictionary::lookup_pairs(std::string_view keys, const Visitor &visit) const {
    if (keys.empty() || keys.size() % 2 || keys.size() > max_reading) return;
    // A pair may have several readings. Discard branches as soon as they
    // cease to be a Mandarin prefix and merge homophones in dictionary order.
    if (keys.size() == 2) {
        auto it = scheme->syllables.find(keys);
        if (it == scheme->syllables.end()) return;
        if (it->second.size() == 1) {
            const auto syllable = it->second.front();
            lookup(VIME_ZH, syllable, false, false, [&](Word w) {
                if (w.reading != syllable) return true;
                return visit({VIME_SHUANGPIN, keys, w.reading, w.text, w.cost, 0});
            });
            return;
        }
    }
    uint64_t boundaries = 0;
    for (size_t bit = 2; bit < keys.size(); bit += 2) boundaries |= uint64_t{1} << bit;
    std::string query, reading;
    std::vector<Word> words;
    auto expand = [&](auto &self, size_t at) -> void {
        auto it = scheme->syllables.find(keys.substr(at, 2));
        if (it == scheme->syllables.end()) return;
        const size_t length = query.size(), spaced = reading.size();
        for (auto part : it->second) {
            query += part;
            if (at) reading += ' ';
            reading += part;
            if (at + 2 == keys.size()) {
                lookup(VIME_ZH, query, false, false, [&](Word w) {
                    if (w.reading != reading) return true;
                    w.language = VIME_SHUANGPIN;
                    w.key = keys;
                    w.breaks = boundaries;
                    words.push_back(w);
                    return true;
                });
            } else {
                bool found = false;
                lookup(VIME_ZH, query, false, true, [&](const Word &) { found = true; return false; });
                if (found) self(self, at + 2);
            }
            query.resize(length);
            reading.resize(spaced);
        }
    };
    expand(expand, 0);
    std::sort(words.begin(), words.end(), [](const Word &a, const Word &b) {
        return std::tie(a.cost, a.reading, a.text) < std::tie(b.cost, b.reading, b.text);
    });
    for (auto &word : words) if (!visit(word)) break;
}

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

bool decode(std::string_view bytes, std::u32string &out) {
    out.clear();
    for (size_t i = 0; i < bytes.size();) {
        const auto lead = static_cast<uint8_t>(bytes[i++]);
        if (lead < 0x80) {
            if (lead < 0x20 || lead == 0x7f) return false;
            out.push_back(lead);
            continue;
        }
        if (lead < 0xc2 || lead > 0xf4) return false;
        const unsigned extra = lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 3;
        char32_t scalar = lead & (0x3f >> extra);
        if (bytes.size() - i < extra) return false;
        for (unsigned j = 0; j < extra; ++j) {
            const auto byte = static_cast<uint8_t>(bytes[i++]);
            if ((byte & 0xc0) != 0x80) return false;
            scalar = (scalar << 6) | (byte & 0x3f);
        }
        if ((extra == 2 && scalar < 0x800) || (extra == 3 && scalar < 0x10000) ||
            (scalar >= 0xd800 && scalar <= 0xdfff) || scalar > 0x10ffff) return false;
        out.push_back(scalar);
    }
    return true;
}

uint32_t checksum(std::span<const uint8_t> data) {
    uint32_t hash = 2166136261u;
    for (const auto byte : data) hash = (hash ^ byte) * 16777619u;
    return hash;
}

bool is_key(uint32_t language, char32_t key) {
    switch (language) {
    case emoji: case ja_next: case s2t: case t2s: case tw: case twvar: case hk: return key > ' ';
    case sp_code: case jpinyin: case initials: case latin: return key >= 'a' && key <= 'z';
    case VIME_KOREAN: case ko_noun: return key >= U'ㄱ' && key <= U'ㅣ';
    case VIME_NINE_KEY: return key >= '2' && key <= '9';
    case VIME_BOPOMOFO: return key >= 0x3105 && key <= 0x3129;
    case VIME_JA: return (key >= 0x3041 && key <= 0x3096) ||
                         (key >= 0x30a1 && key <= 0x30fa) || key == 0x30fc;
    case VIME_SHUANGPIN: return (key >= 'a' && key <= 'z') || key == ';';
    case VIME_JYUTPING: return (key >= 'a' && key <= 'z') || (key >= '1' && key <= '6');
    case VIME_ZH: case VIME_CANGJIE: case VIME_QUICK: case VIME_WUBI:
        return key >= 'a' && key <= 'z';
    default: return false;
    }
}

bool separator(uint32_t language, char32_t key) {
    if (language == VIME_BOPOMOFO)
        return key == U'ˊ' || key == U'ˇ' || key == U'ˋ' || key == U'˙';
    return key == U'\'' && (language == VIME_ZH || language == VIME_NINE_KEY ||
                            language == VIME_JYUTPING || language == VIME_SHUANGPIN);
}

static bool valid_label(std::string_view value) {
    if (value.empty() || value.size() > 255 || value.front() == ' ' || value.back() == ' ' ||
        value.find("  ") != value.npos) return false;
    std::u32string decoded;
    return decode(value, decoded);
}

bool Entry::prepare(std::string_view spelling) {
    if (!valid_label(text) || !valid_label(reading) || cost > 1'000'000 ||
        !valid_label(spelling)) return false;
    std::u32string decoded;
    if (!decode(spelling, decoded) || decoded.size() > max_reading || !language) return false;
    breaks = 0;
    size_t length = 0;
    for (auto it = decoded.rbegin(); it != decoded.rend(); ++it) {
        if (*it == ' ') breaks |= uint64_t{1} << length;
        else if (is_key(language, *it)) ++length;
        else return false;
    }
    key.clear();
    for (char c : spelling) if (c != ' ') key += c;
    return !key.empty();
}

static uint32_t read32(const uint8_t *p) {
    return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
}

Word Dictionary::at(uint32_t i, bool surface) const {
    if (surface) i = read32(reverse + 4 * i);
    if (i >= count) return {};
    const size_t offset = read32(offsets + 4 * i);
    if (record_bytes < 16 || offset > record_bytes - 16) return {};
    const auto *p = records + offset;
    if (offset + 16 + p[1] + p[2] + p[3] > record_bytes) return {};
    const auto *key = reinterpret_cast<const char *>(p + 16);
    return {p[0], {key, p[1]}, {key + p[1], p[2]}, {key + p[1] + p[2], p[3]},
            read32(p + 4), read32(p + 8) | (uint64_t(read32(p + 12)) << 32)};
}

bool Dictionary::header(std::span<const uint8_t> bytes) {
    if (bytes.size() < 16 || bytes.size() > max_bytes ||
        std::memcmp(bytes.data(), "VDIC", 4) || read32(bytes.data() + 4) != format_version)
        return false;
    count = read32(bytes.data() + 8);
    if (!count || count > max_words || bytes.size() < 16 + 8 * count) return false;
    offsets = bytes.data() + 16;
    reverse = offsets + count * 4;
    records = reverse + count * 4;
    record_bytes = bytes.size() - (16 + count * 8);
    classes = 0;
    connections = nullptr;
    cached = false;
    return record_bytes >= count * 16;
}

bool Dictionary::matrix(size_t end) {
    if (end > record_bytes) return false;
    if (end < record_bytes) {
        if (record_bytes - end < 4) return false;
        classes = read32(records + end);
        if (!classes || classes > max_classes || record_bytes - end != 4 + 2 * classes * classes) return false;
        connections = records + end + 4;
    }
    record_bytes = end;
    return true;
}

bool Dictionary::valid_record(const Word &word, std::u32string &decoded) {
    if (word.key.empty() || word.cost > 1'000'000 || !valid_label(word.reading) ||
        !valid_label(word.text) || !decode(word.key, decoded) || decoded.size() > max_reading) return false;
    if (!word.inflected() && ((word.breaks & 1) || (decoded.size() < 64 && word.breaks >> decoded.size())))
        return false;
    for (auto key : decoded) if (!is_key(word.language, key)) return false;
    return true;
}

bool Dictionary::validate(std::span<const uint8_t> bytes) {
    if (!header(bytes) || read32(bytes.data() + 12) != checksum(bytes.subspan(16))) return false;
    const size_t size = record_bytes;
    size_t next = 0;
    uint32_t max_class = 0;
    Word previous{};
    std::u32string decoded;
    for (uint32_t i = 0; i < count; ++i) {
        const auto offset = read32(offsets + 4 * i);
        if (offset != next || size - next < 16) return false;
        const auto *p = records + offset;
        next += 16 + p[1] + p[2] + p[3];
        if (next > size) return false;
        const auto word = at(i, false);
        if (!valid_record(word, decoded)) return false;
        if (word.inflected()) max_class = std::max({max_class, word.left(), word.right()});
        if (std::tie(previous.language, previous.key, previous.cost) >
            std::tie(word.language, word.key, word.cost)) return false;
        previous = word;
    }
    if (!matrix(next) || (max_class && max_class >= classes)) return false;
    // Verify permutation and order after all variable-length records are safe.
    std::vector<bool> seen(count);
    previous = {};
    for (uint32_t i = 0; i < count; ++i) {
        const auto id = read32(reverse + 4 * i);
        if (id >= count || seen[id]) return false;
        seen[id] = true;
        const auto word = at(id, false);
        if (std::tie(previous.language, previous.text, previous.cost) >
            std::tie(word.language, word.text, word.cost)) return false;
        previous = word;
    }
    return true;
}

bool Dictionary::load(std::span<const uint8_t> data) {
    if (data.empty() || data.size() > max_bytes) return false;
    auto bytes = std::shared_ptr<uint8_t>(new uint8_t[data.size()], std::default_delete<uint8_t[]>());
    std::memcpy(bytes.get(), data.data(), data.size());
    storage = bytes;
    return validate({storage.get(), data.size()});
}

namespace {
// A receipt only applies to the same immutable file in trusted local storage.
// Derive all offsets and dimensions from the mapped bytes, never the receipt.
std::string identity(const struct stat &s, uint32_t words, uint32_t hash) {
#ifdef __APPLE__
    auto modified = s.st_mtimespec, changed = s.st_ctimespec;
#else
    auto modified = s.st_mtim, changed = s.st_ctim;
#endif
    return "VimeValidation1 " + std::to_string(format_version) + " " + std::to_string(s.st_dev) +
        " " + std::to_string(s.st_ino) + " " + std::to_string(s.st_size) +
        " " + std::to_string(modified.tv_sec) + " " + std::to_string(modified.tv_nsec) +
        " " + std::to_string(changed.tv_sec) + " " + std::to_string(changed.tv_nsec) +
        " " + std::to_string(words) + " " + std::to_string(hash) + "\n";
}

bool matches(const std::string &path, std::string_view expected) {
    int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return false;
    char buffer[256];
    struct stat info{};
    const bool valid = !fstat(fd, &info) && S_ISREG(info.st_mode) && info.st_size == off_t(expected.size())
        && expected.size() < sizeof(buffer) && read(fd, buffer, sizeof(buffer)) == ssize_t(expected.size())
        && std::string_view(buffer, expected.size()) == expected;
    close(fd);
    return valid;
}

void persist(const std::string &path, std::string_view receipt, const struct stat &source) {
    struct stat existing{};
    if (!lstat(path.c_str(), &existing) && (!S_ISREG(existing.st_mode) ||
        (existing.st_dev == source.st_dev && existing.st_ino == source.st_ino))) return;
    auto temporary = path + ".XXXXXX";
    int fd = mkstemp(temporary.data());
    if (fd < 0) return;
    bool wrote = write(fd, receipt.data(), receipt.size()) == ssize_t(receipt.size());
    if (close(fd) || !wrote || rename(temporary.c_str(), path.c_str())) unlink(temporary.c_str());
}
} // namespace

bool Dictionary::map_file(const char *file, const char *cache_directory) {
    int fd = open(file, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    struct stat info{};
    const bool valid = !fstat(fd, &info) && S_ISREG(info.st_mode) &&
                       info.st_size > 0 && uint64_t(info.st_size) <= max_bytes;
    size_t size = valid ? size_t(info.st_size) : 0;
    void *mapping = valid ? mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0) : MAP_FAILED;
    close(fd);
    if (mapping == MAP_FAILED) return false;
    storage = std::shared_ptr<const uint8_t>(static_cast<uint8_t *>(mapping),
        [size](const uint8_t *p) { munmap(const_cast<uint8_t *>(p), size); });
    std::span<const uint8_t> bytes(storage.get(), size);
    if (!cache_directory || !*cache_directory) return validate(bytes);
    if (!header(bytes)) return false;
    std::string path = std::string(cache_directory) + "/vime-native.validation";
    auto stamp = identity(info, count, read32(bytes.data() + 12));
    if (matches(path, stamp)) {
        const size_t last = read32(offsets + (count - 1) * 4);
        if (last > record_bytes - 16) return false;
        const auto *p = records + last;
        if (!matrix(last + 16 + p[1] + p[2] + p[3])) return false;
        cached = true;
        return true;
    }
    if (!validate(bytes)) return false;
    persist(path, stamp, info);
    return true;
}
} // namespace vime
