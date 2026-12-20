#include "VimeRime.h"
#include "study.h"
#include <chrono>
#include <filesystem>
#include <iostream>
#include <sstream>
#include <sys/resource.h>
using namespace std;
using Clock = chrono::steady_clock;

int main(int argc, char **argv) {
  if (argc != 5)
    return 1;
  string dir = argv[2];
  if (string(argv[3]) == "seed") {
    if (!filesystem::create_directory(dir))
      return 2;
    int n = stoi(argv[4]);
    if (n &&
        vime_rime_userdb_import((dir + "/vime_pinyin.userdb").c_str(),
                                "vime_pinyin", (dir + ".tsv").c_str()) != n)
      return 3;
    return 0;
  }
  if (!filesystem::is_directory(dir))
    return 2;
  study::mode = argv[3];
  auto start = Clock::now();
  if (!vime_rime_start(argv[1], dir.c_str()))
    return 4;
  auto session = vime_rime_create_session();
  string schema, line;
  while (getline(cin, line)) {
    istringstream fields(line);
    string kind, input;
    if (!(fields >> kind >> input >> study::goal >> study::left))
      return 5;
    if (kind == "prior") {
      study::prior[{input, study::goal}] = stod(study::left);
      continue;
    }
    if (kind != schema) {
      if (!vime_rime_select_schema(session, kind.c_str()))
        return 6;
      schema = kind;
    }
    study::called = study::reachable = study::returned = false;
    study::trace = string(argv[4]) == "0";
    for (int i = 0; i < 2; i++) {
      vime_rime_clear(session);
      auto t = Clock::now();
      if (!vime_rime_set_input(session, input.c_str()))
        return 7;
      auto snap = vime_rime_snapshot(session, 60);
      auto end = Clock::now();
      if (!i) {
        cout << study::called << ' ' << study::reachable << ' '
             << study::returned << ' '
             << chrono::duration<double, milli>(end - start).count();
        study::trace = false;
      } else {
        cout << ' ' << chrono::duration<double, micro>(end - t).count();
        for (int j = 0; j < snap.candidateCount; j++) {
          auto &c = snap.candidates[j];
          cout << '\t'
               << (c.coversInput ? c.userPhrase   ? 'U'
                                   : c.sentence   ? 'S'
                                   : c.completion ? 'C'
                                                  : 'W'
                                 : 'P')
               << (c.correction ? '1' : '0')
               << (c.genuine ? c.genuine : c.text);
        }
        cout << '\n';
      }
      vime_rime_snapshot_free(&snap);
    }
  }
  rusage usage{};
  getrusage(RUSAGE_SELF, &usage);
  cout << usage.ru_maxrss << endl;
  vime_rime_destroy_session(session);
  vime_rime_stop();
}
