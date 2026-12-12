#include "dictionary.hpp"

namespace vime {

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

bool is_key(uint32_t language, char32_t key) {
    if (language == VIME_ZH) return key >= 'a' && key <= 'z';
    return language == VIME_JA && ((key >= 0x3041 && key <= 0x3096) ||
           (key >= 0x30a1 && key <= 0x30fa) || key == 0x30fc);
}

uint32_t checksum(std::span<const uint8_t> data) {
    uint32_t hash = 2166136261u;
    for (const auto byte : data) hash = (hash ^ byte) * 16777619u;
    return hash;
}

bool validate(const Entry &entry, std::u32string &keys, uint64_t &breaks) {
    if (entry.text.empty() || entry.text.size() > 256 || entry.cost > 1000000 ||
        entry.reading.empty() || entry.reading.size() > 4 * max_reading) return false;
    std::u32string decoded;
    if (!decode(entry.text, decoded) || !decode(entry.reading, decoded) ||
        decoded.size() > max_reading) return false;
    breaks = 0;
    keys.clear();
    bool space = false;
    for (auto it = decoded.rbegin(); it != decoded.rend(); ++it) {
        if (*it == ' ' && entry.language == VIME_ZH) {
            if (space || keys.empty()) return false;
            breaks |= uint64_t{1} << keys.size();
            space = true;
        } else {
            if (!is_key(entry.language, *it)) return false;
            keys.push_back(*it);
            space = false;
        }
    }
    return !space;
}

static uint32_t read32(std::span<const uint8_t> &data) {
    uint32_t value = 0;
    for (unsigned i = 0; i < 4; ++i) value |= uint32_t(data[i]) << (8 * i);
    data = data.subspan(4);
    return value;
}

bool Dictionary::load(std::span<const uint8_t> data) {
    if (data.size() < 16 || data.size() > max_bytes ||
        std::string_view(reinterpret_cast<const char *>(data.data()), 4) != "VDIC") return false;
    data = data.subspan(4);
    if (read32(data) != 1) return false;
    const auto count = read32(data);
    const auto hash = read32(data);
    if (!count || count > max_words || checksum(data) != hash) return false;

    std::u32string keys;
    for (uint32_t i = 0; i < count; ++i) {
        if (data.size() < 16) return false;
        const auto language = read32(data);
        const auto cost = read32(data);
        const auto nr = read32(data);
        const auto nt = read32(data);
        if (nr > 4 * max_reading || nt > 256 || data.size() < nr + nt) return false;
        const auto *p = reinterpret_cast<const char *>(data.data());
        Entry entry{language, {p, nr}, {p + nr, nt}, cost};
        data = data.subspan(nr + nt);
        uint64_t breaks;
        if (!validate(entry, keys, breaks)) return false;
        uint32_t node = language - 1;
        for (char32_t key : keys) {
            auto [child, inserted] = nodes[node].children.try_emplace(key, uint32_t(nodes.size()));
            node = child->second;
            if (inserted) {
                if (nodes.size() >= 500000) return false;
                nodes.emplace_back();
            }
        }
        auto &words = nodes[node].words;
        if (words.size() >= 512) return false;
        words.push_back({std::move(entry.reading), std::move(entry.text), cost, breaks});
    }
    return data.empty();
}
} // namespace vime
