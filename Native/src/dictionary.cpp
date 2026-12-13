#include "dictionary.hpp"
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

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
    case jpinyin: case initials: case latin: return key >= 'a' && key <= 'z';
    case VIME_KOREAN: case ko_noun: return key >= U'ㄱ' && key <= U'ㅣ';
    case VIME_NINE_KEY: return key >= '2' && key <= '9';
    case VIME_BOPOMOFO: return key >= 0x3105 && key <= 0x3129;
    case VIME_JA: return (key >= 0x3041 && key <= 0x3096) ||
                         (key >= 0x30a1 && key <= 0x30fa) || key == 0x30fc;
    case VIME_SHUANGPIN: return (key >= 'a' && key <= 'z') || key == ';';
    case VIME_ZH: case VIME_CANGJIE: case VIME_QUICK: case VIME_WUBI: case VIME_JYUTPING:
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
    const auto *p = records + read32(offsets + 4 * i);
    const auto *key = reinterpret_cast<const char *>(p + 16);
    return {p[0], {key, p[1]}, {key + p[1], p[2]}, {key + p[1] + p[2], p[3]},
            read32(p + 4), read32(p + 8) | (uint64_t(read32(p + 12)) << 32)};
}

bool Dictionary::validate(std::span<const uint8_t> bytes) {
    if (bytes.size() < 16 || bytes.size() > max_bytes ||
        std::memcmp(bytes.data(), "VDIC", 4) || read32(bytes.data() + 4) != format_version)
        return false;
    count = read32(bytes.data() + 8);
    if (!count || count > max_words || bytes.size() < 16 + 8 * count ||
        read32(bytes.data() + 12) != checksum(bytes.subspan(16))) return false;
    offsets = bytes.data() + 16;
    reverse = offsets + count * 4;
    records = reverse + count * 4;
    const size_t size = bytes.size() - (16 + count * 8);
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
        if (word.key.empty() || word.cost > 1'000'000 || !valid_label(word.reading) ||
            !valid_label(word.text) || !decode(word.key, decoded) || decoded.size() > max_reading) return false;
        if (word.inflected()) {
            max_class = std::max({max_class, word.left(), word.right()});
        } else if ((word.breaks & 1) || (decoded.size() < 64 && word.breaks >> decoded.size())) {
            return false;
        }
        for (auto key : decoded) if (!is_key(word.language, key)) return false;
        if (std::tie(previous.language, previous.key, previous.cost) >
            std::tie(word.language, word.key, word.cost)) return false;
        previous = word;
    }
    if (next != size) {
        if (size - next < 4) return false;
        classes = read32(records + next);
        if (!classes || classes > max_classes || size - next != 4 + 2 * classes * classes) return false;
        connections = records + next + 4;
    }
    if (max_class && max_class >= classes) return false;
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

bool Dictionary::map_file(const char *file) {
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
    return validate({storage.get(), size});
}
} // namespace vime
