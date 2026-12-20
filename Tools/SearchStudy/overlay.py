"""Apply the experiment to a fresh, disposable copy of VimeRime."""
import shutil
import sys
from pathlib import Path

here = Path(__file__).resolve().parent
out = Path(sys.argv[1])
shutil.copytree(here.parents[1]/'Dependencies/VimeRime', out,
                ignore=shutil.ignore_patterns('.build', '.swiftpm'))
gear = out/'Sources/CRime/vendor/librime/src/rime/gear'
shutil.copy(here/'study.h', gear)
def patch(name, edits):
    path = gear/name
    text = path.read_text()
    for before, after in edits:
        if text.count(before) != 1:
            raise ValueError((name, before))
        text = text.replace(before, after)
    path.write_text('#include "study.h"\n'+text)

patch('script_translator.cc', [
    ('if (has_at_least_two_syllables && !has_reliable_phrase &&\n      !has_reliable_user_phrase)',
     'if (has_at_least_two_syllables && (study::mode == "force" || (!has_reliable_phrase && !has_reliable_user_phrase)))'),
    ('                             max_sentences_, sentence_cutoff_threshold_);',
     'study::mode == "beam64" ? 64 : max_sentences_, sentence_cutoff_threshold_);'),
    ('homophones.size() < translator_->max_homophones()',
     'homophones.size() < (study::mode == "wide" ? 8 : translator_->max_homophones())'),
    ('kMaxSyllablesForUserPhraseQuery = 5;',
     'kMaxSyllablesForUserPhraseQuery = study::mode == "depth" ? 3 : 5;')])
patch('poet.cc', [
    ('size_t beam_width =\n      max_sentences * 3;',
     'if (study::trace) study::check(graph,total_length);\n  size_t beam_width = max_sentences * 3;'),
    ('// The beam is descending', '''if (study::mode == "early")
            weight += study::bonus(source_line.empty() ? study::left : source_line.entry->text, entry->text);
          // The beam is descending'''),
    ('auto iter = found->second.begin();', '''auto& lines = found->second;
  if (study::mode == "late") {
    for (auto& line : lines) {
      auto prev = study::left;
      for (auto c : line.components()) if (c->entry) {
        line.weight += study::bonus(prev,c->entry->text);
        prev = c->entry->text;
      }
    }
    std::stable_sort(lines.begin(),lines.end(),[](const Line& a,const Line& b){return a.weight>b.weight;});
  }
  auto iter = lines.begin();'''),
    ('results.emplace_back(sentence);', '''if (study::trace && sentence->text() == study::goal) study::returned = true;
    results.emplace_back(sentence);''')])
