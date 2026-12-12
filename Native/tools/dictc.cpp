#include "dictionary.hpp"
#include <algorithm>
#include <array>
#include <charconv>
#include <fstream>
#include <iostream>
#include <numeric>
#include <cstdio>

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
    // The optional typed spelling differs from the reading on non-alphabetic layouts.
    if (split != line.npos && entry.language <= VIME_JA) return false;
    return entry.prepare(split == line.npos ? fields[1] : line.substr(split + 1));
}

static void write32(std::vector<uint8_t> &out, uint32_t n) {
    for (unsigned shift = 0; shift < 32; shift += 8) out.push_back(uint8_t(n >> shift));
}

int main(int argc, char **argv) {
    if (argc != 3) {
        std::cerr << "usage: vime-dictc input.tsv output.vdict\n";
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
    std::sort(rows.begin(), rows.end());
    rows.erase(std::unique(rows.begin(), rows.end(), [](const Entry &a, const Entry &b) {
        return std::tie(a.language, a.key, a.reading, a.text) ==
               std::tie(b.language, b.key, b.reading, b.text);
    }), rows.end());
    std::sort(rows.begin(), rows.end(), [](const Entry &a, const Entry &b) {
        return std::tie(a.language, a.key, a.cost, a.reading, a.text) <
               std::tie(b.language, b.key, b.cost, b.reading, b.text);
    });
    std::vector<uint32_t> reverse(rows.size());
    std::iota(reverse.begin(), reverse.end(), 0u);
    std::sort(reverse.begin(), reverse.end(), [&](uint32_t i, uint32_t j) {
        const Entry &a = rows[i], &b = rows[j];
        return std::tie(a.language, a.text, a.cost, i) < std::tie(b.language, b.text, b.cost, j);
    });
    std::vector<uint8_t> bytes{'V','D','I','C'};
    write32(bytes, format_version);
    write32(bytes, uint32_t(rows.size()));
    write32(bytes, 0);
    size_t position = 0;
    for (const auto &entry : rows) {
        write32(bytes, uint32_t(position));
        position += 16 + entry.key.size() + entry.reading.size() + entry.text.size();
        if (16 + 8 * rows.size() + position > max_bytes) {
            std::cerr << "Dictionary too large\\n";
            return 1;
        }
    }
    for (auto id : reverse) write32(bytes, id);
    bytes.reserve(bytes.size() + position);
    for (const auto &entry : rows) {
        bytes.push_back(uint8_t(entry.language));
        bytes.push_back(uint8_t(entry.key.size()));
        bytes.push_back(uint8_t(entry.reading.size()));
        bytes.push_back(uint8_t(entry.text.size()));
        write32(bytes, entry.cost);
        write32(bytes, uint32_t(entry.breaks));
        write32(bytes, uint32_t(entry.breaks >> 32));
        bytes.insert(bytes.end(), entry.key.begin(), entry.key.end());
        bytes.insert(bytes.end(), entry.reading.begin(), entry.reading.end());
        bytes.insert(bytes.end(), entry.text.begin(), entry.text.end());
    }
    const auto hash = checksum(std::span<const uint8_t>(bytes).subspan(16));
    for (unsigned i = 0; i < 4; ++i) bytes[12 + i] = uint8_t(hash >> (8 * i));
    // Existing readers may still have the previous inode mapped.
    const std::string tmp = std::string(argv[2]) + ".new";
    std::ofstream file(tmp, std::ios::binary);
    file.write(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    file.close();
    if (!file || !Dictionary{}.map_file(tmp.c_str()) || std::rename(tmp.c_str(), argv[2])) {
        std::cerr << "Cannot publish dictionary\\n";
        return 1;
    }
    return 0;
}
