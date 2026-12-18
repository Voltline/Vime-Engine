//
// Copyright RIME Developers
// Distributed under the BSD License
//
// 2011-12-12 GONG Chen <chen.sst@gmail.com>
//
#include <cstdint>
#include <functional>
#include <rime/candidate.h>
#include <rime/common.h>
#include <rime/translation.h>
#include <rime/gear/uniquifier.h>

namespace rime {

class UniquifiedTranslation : public CacheTranslation {
 public:
  UniquifiedTranslation(an<Translation> translation, CandidateList* candidates)
      : CacheTranslation(translation), candidates_(candidates) {
    Uniquify();
  }
  virtual bool Next();

 protected:
  bool Uniquify();
  CandidateList::iterator Find(const an<Candidate>& target);

  // Menu::Prepare only appends. Merging equal candidates preserves the
  // displayed text, so one-based positions survive both wrapping and vector
  // growth. Never retain a reference to a candidate's string across calls.
  static constexpr size_t kSlots = 512;
  std::uint16_t slots_[kSlots] = {};
  size_t indexed_ = 0;

  an<Translation> translation_;
  CandidateList* candidates_;
};

bool UniquifiedTranslation::Next() {
  return CacheTranslation::Next() && Uniquify();
}

static CandidateList::iterator find_text_match(const an<Candidate>& target,
                                               CandidateList::iterator begin,
                                               CandidateList::iterator end) {
  const auto& text = target->text();
  for (auto iter = begin; iter != end; ++iter) {
    if ((*iter)->text() == text) {
      return iter;
    }
  }
  return end;
}

CandidateList::iterator UniquifiedTranslation::Find(const an<Candidate>& target) {
  auto& list = *candidates_;
  // Scan tiny menus directly. Bound probing to 75% load and fall back
  // to the original scan for deep pages without limiting the result count.
  if (list.size() < 8 || list.size() > kSlots * 3 / 4)
    return find_text_match(target, list.begin(), list.end());
  auto slot = [&](const string& text) -> std::uint16_t& {
    size_t i = std::hash<string>{}(text) % kSlots;
    while (slots_[i] && list[slots_[i] - 1]->text() != text)
      i = (i + 1) % kSlots;
    return slots_[i];
  };
  while (indexed_ < list.size()) {
    auto& pos = slot(list[indexed_]->text());
    if (!pos)
      pos = static_cast<std::uint16_t>(indexed_ + 1);
    ++indexed_;
  }
  const auto pos = slot(target->text());
  return pos ? list.begin() + (pos - 1) : list.end();
}

bool UniquifiedTranslation::Uniquify() {
  while (!exhausted()) {
    auto next = Peek();
    auto previous = Find(next);
    if (previous == candidates_->end()) {
      // Encountered a unique candidate.
      return true;
    }
    auto uniquified = As<UniquifiedCandidate>(*previous);
    if (!uniquified) {
      *previous = uniquified =
          New<UniquifiedCandidate>(*previous, "uniquified");
    }
    uniquified->Append(next);
    CacheTranslation::Next();
  }
  return false;
}

// Uniquifier

Uniquifier::Uniquifier(const Ticket& ticket) : Filter(ticket) {}

an<Translation> Uniquifier::Apply(an<Translation> translation,
                                  CandidateList* candidates) {
  return New<UniquifiedTranslation>(translation, candidates);
}

}  // namespace rime
