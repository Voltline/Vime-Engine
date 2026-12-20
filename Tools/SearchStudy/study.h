#pragma once
#include <cmath>
#include <map>
#include <set>
#include <string>
#include <vector>
namespace study {
using namespace std;
inline string mode, goal, left;
inline map<pair<string, string>, double> prior;
inline bool trace, called, reachable, returned;
inline double bonus(const string &prev, const string &next) {
  auto it = prior.find({prev, next});
  return it == prior.end() ? 0 : it->second;
}
template <class Graph> void check(const Graph &graph, size_t length) {
  called = true;
  map<size_t, set<size_t>> paths;
  paths[0].insert(0);
  for (auto &[start, row] : graph) {
    if (!paths.count(start))
      continue;
    for (auto &[end, edges] : row) {
      if (end <= start || (!start && end == length))
        continue;
      for (auto &e : edges)
        for (auto pos : paths[start])
          if (!goal.compare(pos, e->text.size(), e->text))
            paths[end].insert(pos + e->text.size());
    }
  }
  reachable |= paths[length].count(goal.size()) != 0;
}
} // namespace study
