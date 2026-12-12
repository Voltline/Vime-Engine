#include "dictionary.hpp"
#include <algorithm>
#include <array>
#include <charconv>
#include <fstream>
#include <iostream>

using namespace vime;

static bool parse(std::string_view line, Entry &entry) {
    std::array<std::string_view, 3> fields;
    for (auto &field : fields) {
        const auto end = line.find('\t');
        if (end == line.npos) return false;
        field = line.substr(0, end);
        line.remove_prefix(end + 1);
    }
    entry.language = fields[0] == "zh" ? VIME_ZH : fields[0] == "ja" ? VIME_JA : 0;
    entry.reading = fields[1];
    entry.text = fields[2];
    const auto *end = line.data() + line.size();
    const auto result = std::from_chars(line.data(), end, entry.cost);
    std::u32string keys;
    uint64_t breaks;
    return result.ec == std::errc{} && result.ptr == end && validate(entry, keys, breaks);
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
    std::vector<uint8_t> payload;
    uint32_t count = 0;
    const Entry *previous = nullptr;
    for (const auto &entry : rows) {
        // Sorted by cost last. Keep the lowest cost for identical mappings.
        if (previous && previous->language == entry.language &&
            previous->reading == entry.reading && previous->text == entry.text) continue;
        previous = &entry;
        write32(payload, entry.language);
        write32(payload, entry.cost);
        write32(payload, uint32_t(entry.reading.size()));
        write32(payload, uint32_t(entry.text.size()));
        payload.insert(payload.end(), entry.reading.begin(), entry.reading.end());
        payload.insert(payload.end(), entry.text.begin(), entry.text.end());
        ++count;
    }

    std::vector<uint8_t> bytes{'V','D','I','C'};
    write32(bytes, 1);
    write32(bytes, count);
    write32(bytes, checksum(payload));
    bytes.insert(bytes.end(), payload.begin(), payload.end());
    if (!Dictionary{}.load(bytes)) {
        std::cerr << "Dictionary exceeds runtime limits\n";
        return 1;
    }
    std::ofstream file(argv[2], std::ios::binary);
    file.write(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    file.close();
    if (!file) {
        std::cerr << "Cannot write dictionary\n";
        return 1;
    }
    return 0;
}
