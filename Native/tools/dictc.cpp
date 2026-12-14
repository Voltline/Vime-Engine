#include "dictionary.hpp"
#include <algorithm>
#include <array>
#include <charconv>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <numeric>
#include <unordered_map>

using namespace vime;

static bool parse(std::string_view line, Entry &entry) {
    std::array<std::string_view, 3> fields;
    for (auto &field : fields) {
        const auto end = line.find('\t');
        if (end == line.npos) return false;
        field = line.substr(0, end);
        line.remove_prefix(end + 1);
    }
    entry.language = 0;
    for (uint32_t i = 1; i < std::size(language_names); ++i)
        if (fields[0] == language_names[i]) entry.language = i;
    entry.reading = fields[1];
    entry.text = fields[2];
    const auto split = line.find('\t');
    const auto *end = line.data() + std::min(split, line.size());
    const auto result = std::from_chars(line.data(), end, entry.cost);
    if (result.ec != std::errc{} || result.ptr != end) return false;
    if (entry.language == VIME_JA || entry.language == ja_next) {
        if (entry.reading.find(' ') != line.npos || !entry.prepare(entry.language == ja_next ? "next" : fields[1])) return false;
        if (split == line.npos) return true;
        auto ids = line.substr(split + 1);
        const auto tab = ids.find('\t');
        if (tab == ids.npos) return false;
        uint32_t left, right;
        const auto mid = ids.data() + tab;
        auto l = std::from_chars(ids.data(), mid, left);
        auto r = std::from_chars(mid + 1, ids.data() + ids.size(), right);
        if (l.ec != std::errc{} || l.ptr != mid || r.ec != std::errc{} ||
            r.ptr != ids.data() + ids.size() || left >= max_classes || right >= max_classes) return false;
        entry.breaks = left | (uint64_t(right) << 32);
        return true;
    }
    // The optional typed spelling differs from the reading on non-alphabetic layouts.
    if (split != line.npos && entry.language <= VIME_JA) return false;
    return entry.prepare(split == line.npos ? fields[1] : line.substr(split + 1));
}

static void write16(std::vector<uint8_t> &out, uint32_t n) {
    out.push_back(uint8_t(n));
    out.push_back(uint8_t(n >> 8));
}

static void write24(std::vector<uint8_t> &out, uint32_t n) {
    out.push_back(uint8_t(n));
    out.push_back(uint8_t(n >> 8));
    out.push_back(uint8_t(n >> 16));
}

static void write32(std::vector<uint8_t> &out, uint32_t n) {
    for (unsigned shift = 0; shift < 32; shift += 8) out.push_back(uint8_t(n >> shift));
}

int main(int argc, char **argv) {
    if (argc != 3 && argc != 4) {
        std::cerr << "usage: vime-dictc input.tsv output.vdict [connection.txt]\n";
        return 2;
    }
    std::ifstream input(argv[1]);
    std::vector<Entry> rows;
    std::string line;
    size_t number = 0;
    while (std::getline(input, line)) {
        ++number;
        if (line.ends_with('\r')) line.pop_back();
        if (line.empty() || line[0] == '#') continue;
        if (rows.size() == max_words || !parse(line, rows.emplace_back())) {
            std::cerr << "Invalid dictionary entry at line " << number << '\n';
            return 1;
        }
    }
    if (!input.eof() || input.bad() || rows.empty()) {
        std::cerr << "Empty or unreadable dictionary\n";
        return 1;
    }
    std::sort(rows.begin(), rows.end(), [](const Entry &a, const Entry &b) {
        return std::tie(a.language, a.key, a.reading, a.text, a.breaks, a.cost) <
               std::tie(b.language, b.key, b.reading, b.text, b.breaks, b.cost);
    });
    rows.erase(std::unique(rows.begin(), rows.end(), [](const Entry &a, const Entry &b) {
        return std::tie(a.language, a.key, a.reading, a.text, a.breaks) ==
               std::tie(b.language, b.key, b.reading, b.text, b.breaks);
    }), rows.end());
    std::sort(rows.begin(), rows.end(), [](const Entry &a, const Entry &b) {
        return std::tie(a.language, a.key, a.cost, a.reading, a.text, a.breaks) <
               std::tie(b.language, b.key, b.cost, b.reading, b.text, b.breaks);
    });

    std::array<uint32_t, language_count + 1> lang_start{};
    std::array<uint32_t, language_count + 1> lang_block_start{};
    std::array<uint32_t, language_count + 1> rev_lang_start{};
    for (const auto &entry : rows) ++lang_start[entry.language + 1];
    for (uint32_t l = 1; l < language_count; ++l) {
        const uint32_t n = lang_start[l + 1];
        lang_start[l + 1] = lang_start[l] + n;
        lang_block_start[l + 1] = lang_block_start[l] + (n + v4_block_size - 1) / v4_block_size;
    }

    std::vector<uint32_t> reverse;
    for (uint32_t l = 1; l < language_count; ++l) {
        rev_lang_start[l] = uint32_t(reverse.size());
        if (!has_surface_index(l)) continue;
        const uint32_t begin = lang_start[l], end = lang_start[l + 1];
        if (begin == end) continue;
        const size_t base = reverse.size();
        reverse.resize(base + (end - begin));
        std::iota(reverse.begin() + std::ptrdiff_t(base), reverse.end(), begin);
        std::sort(reverse.begin() + std::ptrdiff_t(base), reverse.end(), [&](uint32_t i, uint32_t j) {
            const Entry &a = rows[i], &b = rows[j];
            return std::tie(a.text, a.cost, i) < std::tie(b.text, b.cost, j);
        });
    }
    rev_lang_start[language_count] = uint32_t(reverse.size());

    // Pass 1: count non-elided strings to pick the optimal shared u24 pool.
    std::unordered_map<std::string_view, uint32_t> freq;
    freq.reserve(rows.size());
    for (uint32_t l = 1; l < language_count; ++l) {
        const uint32_t begin = lang_start[l], end = lang_start[l + 1];
        for (uint32_t i = begin; i < end; ++i) {
            const auto &e = rows[i];
            const bool is_head = ((i - begin) % v4_block_size) == 0;
            if (is_head || e.key != rows[i - 1].key) ++freq[e.key];
            if (e.reading != e.key) ++freq[e.reading];
            if (e.text != e.reading) ++freq[e.text];
        }
    }
    std::vector<std::pair<int64_t, std::string_view>> pool_candidates;
    pool_candidates.reserve(freq.size());
    for (const auto &[s, count] : freq) {
        const int64_t len = int64_t(s.size());
        const int64_t savings = int64_t(count) * (len - 2) - (len + 1);
        if (savings > 0) pool_candidates.emplace_back(savings, s);
    }
    std::sort(pool_candidates.begin(), pool_candidates.end(), [](const auto &a, const auto &b) {
        if (a.first != b.first) return a.first > b.first;
        return a.second < b.second;
    });

    std::vector<uint8_t> pool_data;
    std::unordered_map<std::string_view, uint32_t> pool_offset;
    pool_offset.reserve(pool_candidates.size());
    for (const auto &[savings, s] : pool_candidates) {
        (void)savings;
        if (pool_data.size() + 1 + s.size() > v4_pool_limit) break;
        pool_offset.emplace(s, uint32_t(pool_data.size()));
        pool_data.push_back(uint8_t(s.size()));
        pool_data.insert(pool_data.end(), s.begin(), s.end());
    }

    // Pass 2: encode block offsets and packed variable-length records.
    std::vector<uint32_t> block_offsets;
    block_offsets.reserve(lang_block_start[language_count]);
    std::vector<uint8_t> record_data;
    record_data.reserve(rows.size() * 24);
    for (uint32_t l = 1; l < language_count; ++l) {
        const uint32_t begin = lang_start[l], end = lang_start[l + 1];
        const bool inflected = (l == VIME_JA || l == ja_next);
        for (uint32_t i = begin; i < end; ++i) {
            const auto &e = rows[i];
            const bool is_head = ((i - begin) % v4_block_size) == 0;
            if (is_head) block_offsets.push_back(uint32_t(record_data.size()));

            const bool k_same = !is_head && e.key == rows[i - 1].key;
            const bool r_same = e.reading == e.key;
            const bool t_same = e.text == e.reading;

            auto find_pool = [&](std::string_view s, uint32_t &off) {
                auto it = pool_offset.find(s);
                if (it == pool_offset.end()) return false;
                off = it->second;
                return true;
            };
            uint32_t k_off = 0, r_off = 0, t_off = 0;
            const uint8_t k_mode = k_same ? 2u : (find_pool(e.key, k_off) ? 1u : 0u);
            const uint8_t r_mode = r_same ? 2u : (find_pool(e.reading, r_off) ? 1u : 0u);
            const uint8_t t_mode = t_same ? 2u : (find_pool(e.text, t_off) ? 1u : 0u);
            uint8_t b_mode = 0u;
            if (inflected) {
                b_mode = (!is_head && e.breaks == rows[i - 1].breaks) ? 0u : 1u;
            } else if (e.breaks == 0) {
                b_mode = 0u;
            } else if (e.breaks <= 0xFFFFu) {
                b_mode = 1u;
            } else if (e.breaks <= 0xFFFFFFFFu) {
                b_mode = 2u;
            } else {
                b_mode = 3u;
            }

            record_data.push_back(uint8_t(k_mode | (r_mode << 2) | (t_mode << 4) | (b_mode << 6)));
            if (e.cost < 0xFFFFu) {
                write16(record_data, e.cost);
            } else {
                write16(record_data, 0xFFFFu);
                write32(record_data, e.cost);
            }
            if (inflected) {
                if (b_mode == 1u) {
                    const uint32_t packed = uint32_t(e.breaks & 0xFFFu) | (uint32_t((e.breaks >> 32) & 0xFFFu) << 12);
                    write24(record_data, packed);
                }
            } else if (b_mode == 1u) {
                write16(record_data, uint32_t(e.breaks));
            } else if (b_mode == 2u) {
                write32(record_data, uint32_t(e.breaks));
            } else if (b_mode == 3u) {
                write32(record_data, uint32_t(e.breaks));
                write32(record_data, uint32_t(e.breaks >> 32));
            }

            auto emit_str = [&](uint8_t mode, uint32_t off, std::string_view s) {
                if (mode == 2u) return;
                if (mode == 1u) {
                    write24(record_data, off);
                } else {
                    record_data.push_back(uint8_t(s.size()));
                    record_data.insert(record_data.end(), s.begin(), s.end());
                }
            };
            emit_str(k_mode, k_off, e.key);
            emit_str(r_mode, r_off, e.reading);
            emit_str(t_mode, t_off, e.text);
        }
    }

    constexpr size_t fixed_header = 32 + 3 * (language_count + 1) * 4;
    const size_t base_bytes = fixed_header + block_offsets.size() * 4 + reverse.size() * 3 +
                              pool_data.size() + record_data.size();
    if (base_bytes > max_bytes) {
        std::cerr << "Dictionary too large\n";
        return 1;
    }

    std::vector<uint8_t> bytes;
    bytes.reserve(base_bytes);
    bytes.insert(bytes.end(), {'V', 'D', 'I', 'C'});
    write32(bytes, format_version);
    write32(bytes, uint32_t(rows.size()));
    write32(bytes, 0);
    write32(bytes, uint32_t(block_offsets.size()));
    write32(bytes, uint32_t(reverse.size()));
    write32(bytes, uint32_t(pool_data.size()));
    write32(bytes, uint32_t(record_data.size()));
    for (uint32_t v : lang_start) write32(bytes, v);
    for (uint32_t v : lang_block_start) write32(bytes, v);
    for (uint32_t v : rev_lang_start) write32(bytes, v);
    for (uint32_t v : block_offsets) write32(bytes, v);
    for (uint32_t id : reverse) write24(bytes, id);
    bytes.insert(bytes.end(), pool_data.begin(), pool_data.end());
    bytes.insert(bytes.end(), record_data.begin(), record_data.end());

    if (argc == 4) {
        std::ifstream matrix(argv[3]);
        uint32_t width;
        if (!(matrix >> width) || !width || width > max_classes ||
            bytes.size() + 4 + 2 * size_t(width) * size_t(width) > max_bytes) return 1;
        write32(bytes, width);
        bytes.reserve(bytes.size() + 2 * size_t(width) * size_t(width));
        for (size_t i = 0; i < size_t(width) * size_t(width); ++i) {
            int cost;
            if (!(matrix >> cost) || cost < 0 || cost > 65535) return 1;
            bytes.push_back(uint8_t(cost));
            bytes.push_back(uint8_t(cost >> 8));
        }
        matrix >> std::ws;
        if (!matrix.eof() || matrix.bad()) return 1;
    }
    const auto hash = checksum(std::span<const uint8_t>(bytes).subspan(16));
    for (unsigned i = 0; i < 4; ++i) bytes[12 + i] = uint8_t(hash >> (8 * i));
    // Existing readers may still have the previous inode mapped.
    const std::string tmp = std::string(argv[2]) + ".new";
    std::ofstream file(tmp, std::ios::binary);
    file.write(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    file.close();
    if (!file || !Dictionary{}.map_file(tmp.c_str()) || std::rename(tmp.c_str(), argv[2])) {
        std::cerr << "Cannot publish dictionary\n";
        return 1;
    }
    return 0;
}
