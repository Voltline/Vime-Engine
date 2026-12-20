"""Patch a disposable VimeRime package, never the shipping checkout."""
import sys
from pathlib import Path
root = Path(sys.argv[1]).resolve()
if not (root/'Sources/CRime/vendor/librime/src/rime/gear/study.h').exists():
    raise ValueError('Expected the SearchStudy overlay')
src = root/'Sources/CRime/vendor/librime/src/rime'
if sys.argv[2]=='flat':
    p=src/'algo/syllabifier.h'
    s=p.read_text()
    old='using SpellingIndex = map<SyllableId, SpellingPropertiesList>;'
    assert old in s
    p.write_text('#include <algorithm>\n'+s.replace(old,'''class SpellingIndex {
  using Row = std::pair<SyllableId, SpellingPropertiesList>;
  vector<Row> rows;
 public:
  auto begin() const { return rows.begin(); }
  auto end() const { return rows.end(); }
  size_t size() const { return rows.size(); }
  bool empty() const { return rows.empty(); }
  auto find(SyllableId key) const {
    auto it = std::lower_bound(begin(), end(), key, [](const Row& r, auto k){return r.first < k;});
    return it != end() && it->first == key ? it : end();
  }
  SpellingPropertiesList& operator[](SyllableId key) {
    if (rows.empty() || rows.back().first < key) {
      rows.emplace_back(key, SpellingPropertiesList{});
      return rows.back().second;
    }
    auto it = std::lower_bound(rows.begin(), rows.end(), key, [](const Row& r, auto k){return r.first < k;});
    if (it->first != key) it = rows.emplace(it, key, SpellingPropertiesList{});
    return it->second;
  }
};'''))
elif sys.argv[2]=='heap':
    p=src/'dict/dictionary.cc'
    s=p.read_text().replace('vector<Chunk> chunks;', 'vector<Chunk> chunks;\n  bool heap = false;')
    s=s.replace('query_result_->chunks.push_back', 'query_result_->heap = false;\n  query_result_->chunks.push_back')
    i=s.index('  // partial-sort remaining')
    j=s.index('\n}',i)
    s=s[:i]+'''  std::make_heap(chunks.begin()+chunk_index_, chunks.end(),
      [](const auto& a, const auto& b){return dictionary::compare_chunk_by_head_element(b,a);});
  query_result_->heap = true;'''+s[j:]
    i=s.index('  auto& chunk =',s.index('bool DictEntryIterator::FindNextEntry()'))
    j=s.index('\n}',i)
    s=s[:i]+'''  if (!query_result_->heap) {
    auto& c=query_result_->chunks[chunk_index_];
    if (++c.cursor>=c.size) ++chunk_index_;
    if (!exhausted()) Sort();
    return !exhausted();
  }
  auto& chunks=query_result_->chunks;
  auto cmp=[](const auto& a, const auto& b){return dictionary::compare_chunk_by_head_element(b,a);};
  auto begin=chunks.begin()+chunk_index_;
  std::pop_heap(begin,chunks.end(),cmp);
  if (++chunks.back().cursor >= chunks.back().size) chunks.pop_back();
  else std::push_heap(begin,chunks.end(),cmp);
  return !exhausted();'''+s[j:]
    p.write_text(s.replace('  while (num_entries > 0)', '  query_result_->heap = false;\n  while (num_entries > 0)'))
else:
    raise ValueError(sys.argv[2])
