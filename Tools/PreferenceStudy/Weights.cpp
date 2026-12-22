// Public dictionary weights of two-syllable words, read from the compiled
// pinyin table. Reads "keys word" lines on stdin, prints "keys\tword\tweight"
// with the table's weight (natural log of the dictionary's share), or "nan".
#include <rime/dict/table.h>
#include <cmath>
#include <iostream>
#include <map>
#include <sstream>

int main(int argc, char** argv) {
  using namespace rime;
  if (argc != 2) return 2;
  Table table{path(argv[1])};
  if (!table.Load() || !table.metadata()) return 1;
  std::map<std::string, int> ids;
  for (int id = 0; id < static_cast<int>(table.metadata()->num_syllables); ++id)
    ids[table.GetSyllableById(id)] = id;
  std::string line;
  while (std::getline(std::cin, line)) {
    std::istringstream fields(line);
    std::string keys, word;
    fields >> keys >> word;
    double best = NAN;
    // Every split of the keys into two syllables; keep the word's best weight.
    for (size_t cut = 1; cut < keys.size(); ++cut) {
      auto a = ids.find(keys.substr(0, cut)), b = ids.find(keys.substr(cut));
      if (a == ids.end() || b == ids.end()) continue;
      Code code;
      code.push_back(a->second);
      code.push_back(b->second);
      for (TableAccessor it = table.QueryPhrases(code); !it.exhausted(); it.Next()) {
        if (table.GetEntryText(*it.entry()) == word) {
          double w = it.entry()->weight;
          if (std::isnan(best) || w > best) best = w;
        }
      }
    }
    std::cout << keys << '\t' << word << '\t' << best << '\n';
  }
  return 0;
}
