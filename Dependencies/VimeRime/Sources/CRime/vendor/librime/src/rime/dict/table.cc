//
// Copyright RIME Developers
// Distributed under the BSD License
//
// 2011-07-02 GONG Chen <chen.sst@gmail.com>
//
#include <cfloat>
#include <cstring>
#include <algorithm>
#include <cassert>
#include <queue>
#include <utility>
#include <rime/common.h>
#include <rime/algo/syllabifier.h>
#include <rime/dict/table.h>

namespace rime {

const char kTableFormatLatest[] = "Rime::Table/4.0";
const int kTableFormatLowestCompatible = 4.0;

const char kTableFormatPrefix[] = "Rime::Table/";
const size_t kTableFormatPrefixLen = sizeof(kTableFormatPrefix) - 1;

TableAccessor::TableAccessor(TableIndexCode index_code,
                             const List<table::Entry>* list,
                             double credibility,
                             double quality_len)
    : index_code_(index_code),
      entries_(list->at.get()),
      size_(list->size),
      credibility_(credibility),
      quality_len_(quality_len) {}

TableAccessor::TableAccessor(TableIndexCode index_code,
                             const Array<table::Entry>* array,
                             double credibility,
                             double quality_len)
    : index_code_(index_code),
      entries_(array->at),
      size_(array->size),
      credibility_(credibility),
      quality_len_(quality_len) {}

TableAccessor::TableAccessor(TableIndexCode index_code,
                             const table::TailIndex* code_map,
                             double credibility,
                             double quality_len)
    : index_code_(index_code),
      long_entries_(code_map->at),
      size_(code_map->size),
      credibility_(credibility),
      quality_len_(quality_len) {}

bool TableAccessor::exhausted() const {
  if (entries_ || long_entries_) {
    return !(size_ - cursor_);
  }
  return true;
}

size_t TableAccessor::remaining() const {
  if (entries_ || long_entries_) {
    return size_ - cursor_;
  }
  return 0;
}

const table::Entry* TableAccessor::entry() const {
  if (exhausted())
    return NULL;
  if (entries_)
    return &entries_[cursor_];
  else
    return &long_entries_[cursor_].entry;
}

const table::Code* TableAccessor::extra_code() const {
  if (!long_entries_ || cursor_ >= size_)
    return NULL;
  return &long_entries_[cursor_].extra_code;
}

Code TableIndexCode::Expand(const table::Code* suffix) const {
  Code code;
  code.reserve(size_t(length) + (suffix ? suffix->size : 0));
  code.insert(code.end(), ids, ids + length);
  if (suffix)
    code.insert(code.end(), suffix->begin(), suffix->end());
  return code;
}

Code TableAccessor::code() const {
  return index_code_.Expand(extra_code());
}

bool TableAccessor::Next() {
  if (exhausted())
    return false;
  ++cursor_;
  return !exhausted();
}

bool TableQuery::Advance(SyllableId syllable_id,
                         double credibility,
                         double quality_len,
                         size_t last_pos) {
  return Descend(Lookup(syllable_id).next, syllable_id, credibility,
                 quality_len, last_pos);
}

bool TableQuery::Descend(table::PhraseIndex* next,
                         SyllableId syllable_id,
                         double credibility,
                         double quality_len,
                         size_t last_pos) {
  if (!next || level_ >= Code::kIndexCodeMaxLength)
    return false;
  if (level_ == 0)
    lv2_index_ = &next->trunk();
  else if (level_ == 1)
    lv3_index_ = &next->trunk();
  else
    lv4_index_ = &next->tail();
  path_[level_] = {syllable_id, credibility_sum() + credibility,
                   quality_len_sum() + quality_len, last_pos};
  ++level_;
  return true;
}

bool TableQuery::Backdate() {
  if (!level_)
    return false;
  --level_;
  return true;
}

void TableQuery::Reset() {
  level_ = 0;
}

inline static bool node_less(const table::TrunkIndexNode& a,
                             const table::TrunkIndexNode& b) {
  return a.key < b.key;
}

static table::TrunkIndexNode* find_node(table::TrunkIndexNode* first,
                                        table::TrunkIndexNode* last,
                                        const SyllableId& key) {
  table::TrunkIndexNode target;
  target.key = key;
  auto it = std::lower_bound(first, last, target, node_less);
  return it == last || key < it->key ? last : it;
}

// Vime: the ambiguous second syllable is probed many times per key.
// Store one-based child ordinals, including prefixes with no word of
// their own. Zero means absent. Bound the optional index to 512 KiB.
vector<uint16_t> Table::BuildPairIndex() const {
  if (!index_ || index_->size > 512)
    return {};
  const size_t width = index_->size;
  vector<uint16_t> pairs(width * width);
  for (size_t i = 0; i < width; ++i) {
    const auto& next = index_->at[i].next_level;
    if (!next)
      continue;
    const auto& trunk = next->trunk();
    if (trunk.size > width)
      return {};
    for (size_t j = 0; j < trunk.size; ++j) {
      const auto key = static_cast<size_t>(trunk.at[j].key);
      if (key >= width || pairs[i * width + key])
        return {};
      pairs[i * width + key] = static_cast<uint16_t>(j + 1);
    }
  }
  return pairs;
}

inline table::TrunkIndexNode* TableQuery::Find(table::TrunkIndex* index,
                                              SyllableId id) const {
  if (level_ == 1 && pairs_ && static_cast<size_t>(id) < lv1_index_->size) {
    const auto slot = pairs_[path_[0].id * lv1_index_->size + id];
    return slot ? &index->at[slot - 1] : index->end();
  }
  return find_node(index->begin(), index->end(), id);
}

TableQuery::Match TableQuery::Lookup(SyllableId id) const {
  if (level_ == 0) {
    if (!lv1_index_ || static_cast<size_t>(id) >= lv1_index_->size)
      return {};
    auto& node = lv1_index_->at[id];
    return {&node.entries, node.next_level.get()};
  }
  auto* index = level_ == 1 ? lv2_index_ : level_ == 2 ? lv3_index_ : nullptr;
  if (!index)
    return {};
  auto* node = Find(index, id);
  if (node == index->end())
    return {};
  return {&node->entries, node->next_level.get()};
}

TableIndexCode TableQuery::MakeCode(SyllableId next) const {
  assert(level_ + (next >= 0) <= Code::kIndexCodeMaxLength);
  TableIndexCode code;
  for (size_t i = 0; i < level_; ++i)
    code.ids[code.length++] = path_[i].id;
  if (next >= 0)
    code.ids[code.length++] = next;
  return code;
}

TableAccessor TableQuery::Access(SyllableId syllable_id,
                                 double credibility,
                                 double quality_len) const {
  credibility += credibility_sum();
  quality_len += quality_len_sum();
  if (level_ == Code::kIndexCodeMaxLength && lv4_index_)
    return TableAccessor(MakeCode(-1), lv4_index_, credibility, quality_len);
  auto match = Lookup(syllable_id);
  if (!match.entries)
    return {};
  return TableAccessor(MakeCode(syllable_id), match.entries, credibility,
                       quality_len);
}

// string Table::GetString_v1(const table::StringType& x) {
//  return x.str().c_str();
// }

// bool Table::AddString_v1(const string& src, table::StringType* dest,
//                          double /*weight*/) {
//   return CopyString(src, &dest->str());
// }

string Table::GetString(const table::StringType& x) {
  return string_table_->GetString(x.str_id());
}

bool Table::AddString(const string& src,
                      table::StringType* dest,
                      double weight) {
  string_table_builder_->Add(src, weight, &dest->str_id());
  return true;
}

bool Table::OnBuildStart() {
  string_table_builder_.reset(new StringTableBuilder);
  return true;
}

bool Table::OnBuildFinish() {
  string_table_builder_->Build();
  // saving string table image
  size_t image_size = string_table_builder_->BinarySize();
  char* image = Allocate<char>(image_size);
  if (!image) {
    LOG(ERROR) << "Error creating string table image.";
    return false;
  }
  string_table_builder_->Dump(image, image_size);
  metadata_->string_table = image;
  metadata_->string_table_size = image_size;
  string_table_builder_.reset();
  return true;
}

bool Table::OnLoad() {
  string_table_.reset(new StringTable(metadata_->string_table.get(),
                                      metadata_->string_table_size));
  return true;
}

Table::Table(const path& file_path) : MappedFile(file_path) {}

Table::~Table() {}

bool Table::Load() {
  LOG(INFO) << "loading table file: " << file_path();

  if (IsOpen())
    Close();

  if (!OpenReadOnly()) {
    LOG(ERROR) << "Error opening table file '" << file_path() << "'.";
    return false;
  }

  metadata_ = Find<table::Metadata>(0);
  if (!metadata_) {
    LOG(ERROR) << "metadata not found.";
    Close();
    return false;
  }
  if (strncmp(metadata_->format, kTableFormatPrefix, kTableFormatPrefixLen)) {
    LOG(ERROR) << "invalid metadata.";
    Close();
    return false;
  }
  double format_version = atof(&metadata_->format[kTableFormatPrefixLen]);
  if (format_version < kTableFormatLowestCompatible - DBL_EPSILON) {
    LOG(ERROR) << "table format version " << format_version
               << " is no longer supported. please upgrade to version "
               << kTableFormatLatest;
    return false;
  }

  syllabary_ = metadata_->syllabary.get();
  if (!syllabary_) {
    LOG(ERROR) << "syllabary not found.";
    Close();
    return false;
  }
  index_ = metadata_->index.get();
  if (!index_) {
    LOG(ERROR) << "table index not found.";
    Close();
    return false;
  }

  return OnLoad();
}

bool Table::Save() {
  LOG(INFO) << "saving table file: " << file_path();

  if (!index_) {
    LOG(ERROR) << "the table has not been constructed!";
    return false;
  }

  return ShrinkToFit();
}

uint32_t Table::dict_file_checksum() const {
  return metadata_ ? metadata_->dict_file_checksum : 0;
}

bool Table::Build(const Syllabary& syllabary,
                  const Vocabulary& vocabulary,
                  size_t num_entries,
                  uint32_t dict_file_checksum) {
  const size_t kReservedSize = 4096;
  size_t num_syllables = syllabary.size();
  size_t estimated_file_size =
      kReservedSize + 32 * num_syllables + 64 * num_entries;
  LOG(INFO) << "building table.";
  LOG(INFO) << "num syllables: " << num_syllables;
  LOG(INFO) << "num entries: " << num_entries;
  LOG(INFO) << "estimated file size: " << estimated_file_size;
  if (!Create(estimated_file_size)) {
    LOG(ERROR) << "Error creating table file '" << file_path() << "'.";
    return false;
  }

  LOG(INFO) << "creating metadata.";
  metadata_ = Allocate<table::Metadata>();
  if (!metadata_) {
    LOG(ERROR) << "Error creating metadata in file '" << file_path() << "'.";
    return false;
  }
  metadata_->dict_file_checksum = dict_file_checksum;
  metadata_->num_syllables = num_syllables;
  metadata_->num_entries = num_entries;

  if (!OnBuildStart()) {
    return false;
  }

  LOG(INFO) << "creating syllabary.";
  syllabary_ = CreateArray<table::StringType>(num_syllables);
  if (!syllabary_) {
    LOG(ERROR) << "Error creating syllabary.";
    return false;
  } else {
    size_t i = 0;
    for (const string& syllable : syllabary) {
      AddString(syllable, &syllabary_->at[i++], 0.0);
    }
  }
  metadata_->syllabary = syllabary_;

  LOG(INFO) << "creating table index.";
  index_ = BuildIndex(vocabulary, num_syllables);
  if (!index_) {
    LOG(ERROR) << "Error creating table index.";
    return false;
  }
  metadata_->index = index_;

  if (!OnBuildFinish()) {
    return false;
  }

  // at last, complete the metadata
  std::strncpy(metadata_->format, kTableFormatLatest,
               table::Metadata::kFormatMaxLength);
  return true;
}

table::Index* Table::BuildIndex(const Vocabulary& vocabulary,
                                size_t num_syllables) {
  return reinterpret_cast<table::Index*>(
      BuildHeadIndex(vocabulary, num_syllables));
}

table::HeadIndex* Table::BuildHeadIndex(const Vocabulary& vocabulary,
                                        size_t num_syllables) {
  auto index = CreateArray<table::HeadIndexNode>(num_syllables);
  if (!index) {
    return NULL;
  }
  for (const auto& v : vocabulary) {
    int syllable_id = v.first;
    auto& node(index->at[syllable_id]);
    const auto& entries(v.second.entries);
    if (!BuildEntryList(entries, &node.entries)) {
      return NULL;
    }
    if (v.second.next_level) {
      Code code;
      code.push_back(syllable_id);
      auto next_level_index = BuildTrunkIndex(code, *v.second.next_level);
      if (!next_level_index) {
        return NULL;
      }
      node.next_level = reinterpret_cast<table::PhraseIndex*>(next_level_index);
    }
  }
  return index;
}

table::TrunkIndex* Table::BuildTrunkIndex(const Code& prefix,
                                          const Vocabulary& vocabulary) {
  auto index = CreateArray<table::TrunkIndexNode>(vocabulary.size());
  if (!index) {
    return NULL;
  }
  size_t count = 0;
  for (const auto& v : vocabulary) {
    int syllable_id = v.first;
    auto& node(index->at[count++]);
    node.key = syllable_id;
    const auto& entries(v.second.entries);
    if (!BuildEntryList(entries, &node.entries)) {
      return NULL;
    }
    if (v.second.next_level) {
      Code code(prefix);
      code.push_back(syllable_id);
      if (code.size() < Code::kIndexCodeMaxLength) {
        auto next_level_index = BuildTrunkIndex(code, *v.second.next_level);
        if (!next_level_index) {
          return NULL;
        }
        node.next_level =
            reinterpret_cast<table::PhraseIndex*>(next_level_index);
      } else {
        auto tail_index = BuildTailIndex(code, *v.second.next_level);
        if (!tail_index) {
          return NULL;
        }
        node.next_level = reinterpret_cast<table::PhraseIndex*>(tail_index);
      }
    }
  }
  return index;
}

table::TailIndex* Table::BuildTailIndex(const Code& prefix,
                                        const Vocabulary& vocabulary) {
  if (vocabulary.find(-1) == vocabulary.end()) {
    return NULL;
  }
  const auto& page(vocabulary.find(-1)->second);
  DLOG(INFO) << "page size: " << page.entries.size();
  auto index = CreateArray<table::LongEntry>(page.entries.size());
  if (!index) {
    return NULL;
  }
  size_t count = 0;
  for (const auto& src : page.entries) {
    DLOG(INFO) << "count: " << count;
    DLOG(INFO) << "entry: " << src->text;
    auto& dest(index->at[count++]);
    size_t extra_code_length = src->code.size() - Code::kIndexCodeMaxLength;
    DLOG(INFO) << "extra code length: " << extra_code_length;
    dest.extra_code.size = extra_code_length;
    dest.extra_code.at = Allocate<SyllableId>(extra_code_length);
    if (!dest.extra_code.at) {
      LOG(ERROR) << "Error creating code sequence; file size: " << file_size();
      return NULL;
    }
    std::copy(src->code.begin() + Code::kIndexCodeMaxLength, src->code.end(),
              dest.extra_code.begin());
    BuildEntry(*src, &dest.entry);
  }
  return index;
}

Array<table::Entry>* Table::BuildEntryArray(const ShortDictEntryList& entries) {
  auto array = CreateArray<table::Entry>(entries.size());
  if (!array) {
    return NULL;
  }
  for (size_t i = 0; i < entries.size(); ++i) {
    if (!BuildEntry(*entries[i], &array->at[i])) {
      return NULL;
    }
  }
  return array;
}

bool Table::BuildEntryList(const ShortDictEntryList& src,
                           List<table::Entry>* dest) {
  if (!dest)
    return false;
  dest->size = src.size();
  dest->at = Allocate<table::Entry>(src.size());
  if (!dest->at) {
    LOG(ERROR) << "Error creating table entries; file size: " << file_size();
    return false;
  }
  size_t i = 0;
  for (auto d = src.begin(); d != src.end(); ++d, ++i) {
    if (!BuildEntry(**d, &dest->at[i]))
      return false;
  }
  return true;
}

bool Table::BuildEntry(const ShortDictEntry& dict_entry, table::Entry* entry) {
  if (!entry)
    return false;
  if (!AddString(dict_entry.text, &entry->text, dict_entry.weight)) {
    LOG(ERROR) << "Error creating table entry '" << dict_entry.text
               << "'; file size: " << file_size();
    return false;
  }
  entry->weight = static_cast<table::Weight>(dict_entry.weight);
  return true;
}

bool Table::GetSyllabary(Syllabary* result) {
  if (!result || !syllabary_)
    return false;
  for (size_t i = 0; i < syllabary_->size; ++i) {
    result->insert(GetSyllableById(static_cast<SyllableId>(i)));
  }
  return true;
}
string Table::GetSyllableById(SyllableId syllable_id) {
  if (!syllabary_ || syllable_id < 0 ||
      syllable_id >= static_cast<SyllableId>(syllabary_->size))
    return string();
  return GetString(syllabary_->at[syllable_id]);
}

TableAccessor Table::QueryWords(SyllableId syllable_id) {
  TableQuery query(index_);
  return query.Access(syllable_id);
}

TableAccessor Table::QueryPhrases(const Code& code) {
  if (code.empty())
    return TableAccessor();
  TableQuery query(index_);
  for (size_t i = 0; i < Code::kIndexCodeMaxLength; ++i) {
    if (code.size() == i + 1)
      return query.Access(code[i]);
    if (!query.Advance(code[i]))
      return TableAccessor();
  }
  return query.Access(-1);
}

// log(0.05) ≈ -3.0
const double kPenaltyForAmbiguousSyllable = -2.995732274;

bool Table::Query(const SyllableGraph& syll_graph,
                  size_t start_pos,
                  TableQueryResult* result,
                  const uint16_t* pairs) {
  if (!result || !index_ || start_pos >= syll_graph.interpreted_length)
    return false;
  result->clear();
  std::queue<pair<size_t, TableQuery>> q;
  // T9 abbreviations revisit the same digit from many different prefixes.
  // Index its paths once per position, for the lifetime of this lookup only.
  // Small sets use the existing ordered lookup. This crossover changes
  // only the lookup representation, never the set or order of paths.
  constexpr size_t kDenseSpellings = 16;
  using Paths = const SpellingPropertiesList*;
  map<size_t, vector<Paths>> rows;
  TableQuery initial_state(index_, pairs);
  q.push({start_pos, initial_state});
  while (!q.empty()) {
    size_t current_pos = q.front().first;
    TableQuery query(std::move(q.front().second));
    q.pop();
    auto index = syll_graph.indices.find(current_pos);
    if (index == syll_graph.indices.end()) {
      continue;
    }
    if (query.level() == Code::kIndexCodeMaxLength) {
      TableAccessor accessor(query.Access(-1));
      if (!accessor.exhausted()) {
        (*result)[current_pos].push_back(std::move(accessor));
      }
      continue;
    }
    const auto& spellings = index->second;
    // Resolve the prefix once for all spellings. A prefix with no words
    // may still lead to longer entries and must remain searchable.
    auto visit = [&](SyllableId syll_id, const SpellingPropertiesList& paths,
                     TableQuery::Match match) {
      if (!match.entries)
        return;
      for (auto props : paths) {
        size_t end_pos = props->end_pos;

        double penalty = 0.0;
        if (false) {
          size_t last_pos = query.last_pos();
          if (props->ambiguous_source_positions.count(last_pos)) {
            penalty = kPenaltyForAmbiguousSyllable;
            DLOG(INFO) << "conditional penalty applied: ambiguous path ["
                       << last_pos << ", " << end_pos << ")";
          }
        }
        double next_credibility = props->credibility + penalty;

        // 全碼匹配長度積分
        bool is_normal_spelling = props->type == kNormalSpelling;
        double delta_quality_len =
            (is_normal_spelling ? 1.0 : 0.0) * (end_pos - current_pos);
        if (match.entries->size) {
          (*result)[end_pos].emplace_back(
              query.MakeCode(syll_id), match.entries,
              next_credibility + query.credibility_sum(),
              delta_quality_len + query.quality_len_sum());
        }
        if (end_pos < syll_graph.interpreted_length &&
            query.Descend(match.next, syll_id, next_credibility,
                          delta_quality_len, current_pos)) {
          q.push({end_pos, query});
          query.Backdate();
        }
      }
    };
    // Both indices have unique, ascending syllable IDs. Iterating the smaller
    // side preserves traversal order, including all paths for each match.
    // Ambiguous spellings can otherwise probe a tiny trunk hundreds of times.
    const auto* trunk = query.trunk_index();
    if (trunk && trunk->size < spellings.size()) {
      const vector<Paths>* row = nullptr;
      if (pairs && spellings.size() >= kDenseSpellings) {
        auto& slots = rows[current_pos];
        if (slots.empty()) {
          slots.resize(index_->size);
          for (const auto& spelling : spellings)
            if (static_cast<size_t>(spelling.first) < slots.size())
              slots[spelling.first] = &spelling.second;
        }
        row = &slots;
      }
      for (const auto& node : *trunk) {
        Paths paths = nullptr;
        if (row && static_cast<size_t>(node.key) < row->size()) {
          paths = (*row)[node.key];
        } else {
          auto match = spellings.find(node.key);
          if (match != spellings.end())
            paths = &match->second;
        }
        if (paths)
          visit(node.key, *paths, {&node.entries, node.next_level.get()});
      }
    } else {
      for (const auto& spelling : spellings)
        visit(spelling.first, spelling.second, query.Lookup(spelling.first));
    }
  }
  return !result->empty();
}

string Table::GetEntryText(const table::Entry& entry) {
  return GetString(entry.text);
}

}  // namespace rime
