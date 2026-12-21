// Converts stdin lines to simplified Chinese with the bundled OpenCC data
// (t2s.json), for natural.py. Usage: simplify <RimeData.bundle> < in > out
#include <cstdio>
#include <iostream>
#include <string>
#include "VimeRime.h"

int main(int argc, char **argv) {
    if (argc != 2) { std::fprintf(stderr, "usage: simplify <RimeData.bundle>\n"); return 2; }
    vime_rime_opencc_set_shared_data(argv[1]);
    std::string line;
    while (std::getline(std::cin, line)) {
        char *out = vime_rime_opencc_convert("t2s.json", line.c_str());
        // Like the engine's to_traditional: no conversion means no change.
        std::cout << (out ? out : line.c_str()) << '\n';
        if (out) vime_rime_string_free(out);
    }
    return 0;
}
