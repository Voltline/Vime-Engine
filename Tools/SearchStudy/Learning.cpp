// Synthetic LevelDB only. Never open an existing user dictionary.
#include <rime/dict/level_db.h>
#include <rime/dict/user_dictionary.h>
#include "VimeRime.h"
#include <fstream>
#include <set>
#include <filesystem>
#include <cassert>
#include <iostream>
#ifdef NDEBUG
#error Assertions must be enabled
#endif

int main(int argc, char** argv) {
  using namespace rime;
  assert(argc == 2 && std::filesystem::create_directory(argv[1]));
  UserDbValue value;
  assert(value.Unpack("  unknown=1 c=-4  d=20000 t=42 "));
  assert(value.commits == -4 && value.dee == 10000 && value.tick == 42);
  assert(value.Unpack("d=1e999 c=0 c=2") && value.dee == 0 && value.commits == 2);
  assert(!value.Unpack("t=bad"));
  const string key = "cha yuan \t茶园";
  DictEntry entry;
  entry.custom_code = "cha yuan";
  entry.text = "茶园";
  string data;
  for (int pass = 0; pass < 2; ++pass) {
    auto db = std::make_shared<LevelDb>(path(argv[1]), "study", "userdb");
    UserDictionary a("study", db), b("study", db);
    assert(a.Load() && b.Load());
    if (!pass) {
      assert(a.NewTransaction());
      assert(a.UpdateEntry(entry, 1) && b.UpdateEntry(entry, 1));
      assert(b.tick() == 2 && b.RevertRecentTransaction());
      assert(!db->Fetch(key, &data) && a.tick() == 0);
      assert(b.NewTransaction());
      assert(b.UpdateEntry(entry, 1) && a.UpdateEntry(entry, 1));
      assert(a.CommitPendingTransaction());
      assert(a.NewTransaction() && a.UpdateEntry(entry, -1));
      assert(b.RevertRecentTransaction());
    }
    assert(a.tick() == 2 && b.tick() == 2);
    assert(db->MetaFetch("/tick", &data) && data == "2");
    assert(db->Fetch(key, &data) && value.Unpack(data));
    assert(value.tick == 2 && value.commits == 2);
  }
  const string root = string(argv[1]) + "/";
  const string input = root + "seed.tsv", output = root + "export.tsv";
  std::set<string> expected;
  {
    std::ofstream stream(input);
    for (int i = 1; i <= 10000; ++i) {
      const string row = "茶园" + std::to_string(i) + "\tcha yuan\t" + std::to_string(i);
      expected.insert(row);
      stream << row << '\n';
    }
  }
  const auto db = root + "seed.userdb";
  assert(vime_rime_userdb_import(db.c_str(), "seed", input.c_str()) == 10000);
  assert(vime_rime_userdb_export(db.c_str(), "seed", output.c_str()) == 10000);
  std::ifstream stream(output);
  for (string row; std::getline(stream, row);)
    if (!row.empty() && row[0] != '#')
      assert(expected.erase(row) == 1);
  assert(expected.empty());
  std::cout << "learning checks passed\n";
}
