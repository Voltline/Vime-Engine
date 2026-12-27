#include "VimeRime.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <unordered_map>
#include <vector>

#include <rime/candidate.h>
#include <rime/composition.h>
#include <rime/config.h>
#include <rime/context.h>
#include <rime/deployer.h>
#include <rime/dict/db_utils.h>
#include <rime/dict/dictionary.h>
#include <rime/dict/level_db.h>
#include <rime/dict/table_db.h>
#include <rime/dict/tsv.h>
#include <rime/dict/user_db.h>
#include <rime/dict/table.h>
#include <rime/gear/opencc.h>
#include <rime/gear/translator_commons.h>
#include <rime/menu.h>
#include <rime/lever/deployment_tasks.h>
#include <rime/schema.h>
#include <rime/service.h>
#include <rime/ticket.h>
#include <rime/setup.h>
#include <rime_api.h>

#include <DictConverter.hpp>

extern "C" bool (*vime_rime_learning_filter)(const char *) = nullptr;

namespace {

std::mutex start_lock;
bool started = false;
std::string shared_dir, user_dir;

RimeApi *api() { return rime_get_api(); }

using Syllables = std::vector<rime::SyllableId>;

/// What a session committed last, kept until a snapshot hands it out.
struct LastCommit {
    std::string text;
    std::string word;
    Syllables code;
};
std::mutex commit_lock;
std::map<VimeRimeSession, LastCommit> last_commits;

std::string join(const Syllables &code) {
    std::string result;
    for (auto id : code) {
        if (!result.empty()) result += ' ';
        result += std::to_string(id);
    }
    return result;
}

Syllables split(const char *text) {
    Syllables code;
    std::istringstream stream(text ? text : "");
    int id;
    while (stream >> id) code.push_back(id);
    return code;
}

size_t utf8_length(const std::string &text) {
    return size_t(std::count_if(text.begin(), text.end(), [](char c) { return (c & 0xC0) != 0x80; }));
}

/// Drops the first `count` UTF-8 characters.
std::string utf8_drop(const std::string &text, size_t count) {
    size_t i = 0;
    while (i < text.size() && count > 0) {
        ++i;
        while (i < text.size() && (text[i] & 0xC0) == 0x80) ++i;
        --count;
    }
    return text.substr(i);
}

/// Remembers the composition's last dictionary word when it ends the input.
void record_commit(VimeRimeSession session, rime::Context *ctx) {
    LastCommit last;
    last.text = ctx->GetCommitText();
    const rime::Composition &composition = ctx->composition();
    if (!composition.empty() && composition.back().end >= ctx->input().length()) {
        auto selected = composition.back().GetSelectedCandidate();
        // A candidate converting only part of the segment leaves raw letters.
        if (selected && selected->end() >= composition.back().end) {
            auto genuine = rime::Candidate::GetGenuineCandidate(selected);
            if (auto sentence = rime::As<rime::Sentence>(genuine)) {
                if (!sentence->components().empty()) {
                    last.word = sentence->components().back().text;
                    const rime::Code &code = sentence->components().back().code;
                    last.code.assign(code.begin(), code.end());
                }
            } else if (auto phrase = rime::As<rime::Phrase>(genuine)) {
                last.word = phrase->text();
                last.code.assign(phrase->code().begin(), phrase->code().end());
            } else if (genuine->type() == "reverse_lookup") {
                // 五笔's z lookup: a word by its text, with no code of the schema.
                last.word = genuine->text();
            }
        }
    }
    std::lock_guard<std::mutex> lock(commit_lock);
    last_commits[session] = last;
}

std::mutex opencc_lock;
std::unordered_map<std::string, std::unique_ptr<rime::Opencc>> opencc_converters;
/// The shared data directory whose `opencc/` folder the converters read.
/// Kept apart from `shared_dir` (written by vime_rime_start under its own
/// lock) so conversion works, and is safe, before and without the engine.
std::string opencc_shared_dir;

bool valid_opencc_config_name(const char *config) {
    if (!config || !*config) return false;
    std::string name(config);
    return name.find('/') == std::string::npos
        && name.find('\\') == std::string::npos
        && name.find("..") == std::string::npos;
}

bool convert_with_opencc(const std::string &config, const std::string &text, std::string *result) {
    std::lock_guard<std::mutex> lock(opencc_lock);
    if (opencc_shared_dir.empty()) return false;
    auto &converter = opencc_converters[config];
    if (!converter) {
        rime::path path = rime::path(opencc_shared_dir) / "opencc" / config;
        converter.reset(new rime::Opencc(path));
    }
    return converter->ConvertText(text, result);
}

std::string to_traditional(const std::string &config, const std::string &text) {
    std::string result;
    return convert_with_opencc(config, text, &result) ? result : text;
}

constexpr size_t kMaxTextSpellings = 8;

/// Syllables of each single character in a table, read once per table.
std::mutex readings_lock;
uint32_t readings_checksum = 0;
std::unordered_map<std::string, Syllables> character_syllables;

struct Continuation {
    const rime::table::Entry *entry;
    // The caller owns the immutable prefixes until after sorting and emission.
    const Syllables *prefix;
    rime::SyllableId next;
    rime::SyllableId last = -1;

    Syllables remaining(size_t consumed) const {
        Syllables code(prefix->begin() + std::min(consumed, prefix->size()), prefix->end());
        if (consumed <= prefix->size()) code.push_back(next);
        if (last >= 0 && consumed <= prefix->size() + 1) code.push_back(last);
        return code;
    }
};

const rime::table::TrunkIndexNode *find_node(const rime::table::PhraseIndex *index, rime::SyllableId key) {
    if (!index) return nullptr;
    for (const auto &node : index->trunk())
        if (node.key == key) return &node;
    return nullptr;
}

/// Phrases one or two syllables longer than `prefix`, read from the
/// table's index: three trunk levels by syllable, then a tail of longer codes.
void append_continuations(rime::Table *table, const Syllables &prefix,
                          std::vector<Continuation> &found) {
    auto *metadata = table->metadata();
    const rime::table::Index *index = metadata ? metadata->index.get() : nullptr;
    if (!index || prefix.empty() || prefix[0] < 0 || size_t(prefix[0]) >= index->size) return;
    auto add = [&](const rime::List<rime::table::Entry> &entries, rime::SyllableId next) {
        for (const auto &entry : entries) found.push_back({&entry, &prefix, next});
    };
    const rime::table::HeadIndexNode &head = index->at[prefix[0]];
    if (prefix.size() == 1) {
        if (auto *next = head.next_level.get())
            for (const auto &node : next->trunk()) add(node.entries, node.key);
        return;
    }
    const rime::table::TrunkIndexNode *second = find_node(head.next_level.get(), prefix[1]);
    if (!second) return;
    if (prefix.size() == 2) {
        if (auto *next = second->next_level.get())
            for (const auto &node : next->trunk()) {
                add(node.entries, node.key);
                if (auto *tail = node.next_level.get())
                    for (const auto &item : tail->tail())
                        if (item.extra_code.size == 1)
                            found.push_back({&item.entry, &prefix, node.key, *item.extra_code.begin()});
            }
        return;
    }
    const rime::table::TrunkIndexNode *third = find_node(second->next_level.get(), prefix[2]);
    if (!third || !third->next_level.get()) return;
    size_t extra = prefix.size() - 3;
    for (const auto &item : third->next_level.get()->tail()) {
        size_t size = item.extra_code.size;
        if (size <= extra || size > extra + 2) continue;
        if (!std::equal(prefix.begin() + 3, prefix.end(), item.extra_code.begin())) continue;
        const auto *suffix = item.extra_code.begin() + extra;
        found.push_back({&item.entry, &prefix, suffix[0], size == extra + 2 ? suffix[1] : -1});
    }
}

char *copy(const char *text) {
    if (!text) return nullptr;
    size_t length = std::strlen(text);
    char *result = static_cast<char *>(std::malloc(length + 1));
    if (result) std::memcpy(result, text, length + 1);
    return result;
}

template <typename F>
bool guarded(F body) {
    try {
        return body();
    } catch (...) {
        return false;
    }
}

}  // namespace

bool vime_rime_start(const char *shared, const char *user) {
    std::lock_guard<std::mutex> lock(start_lock);
    if (started) return true;
    return guarded([&] {
        shared_dir = shared;
        user_dir = user;
        {
            std::lock_guard<std::mutex> lock(opencc_lock);
            if (opencc_shared_dir != shared_dir) {
                opencc_shared_dir = shared_dir;
                opencc_converters.clear();
            }
        }
        RIME_STRUCT(RimeTraits, traits);
        traits.shared_data_dir = shared_dir.c_str();
        traits.user_data_dir = user_dir.c_str();
        traits.prebuilt_data_dir = shared_dir.c_str();
        traits.distribution_name = "Vime";
        traits.distribution_code_name = "vime";
        traits.distribution_version = "1";
        traits.app_name = "rime.vime";
        traits.min_log_level = 3;
        api()->setup(&traits);
        api()->initialize(&traits);
        started = true;
        return true;
    });
}

void vime_rime_stop(void) {
    std::lock_guard<std::mutex> lock(start_lock);
    if (!started) return;
    guarded([] { api()->finalize(); return true; });
    {
        std::lock_guard<std::mutex> lock(opencc_lock);
        opencc_converters.clear();
    }
    {
        std::lock_guard<std::mutex> lock(readings_lock);
        character_syllables.clear();
        readings_checksum = 0;
    }
    started = false;
}

bool vime_rime_build(const char *shared, const char *user, const char *staging) {
    return guarded([&] {
        rime::Deployer &deployer = rime::Service::instance().deployer();
        deployer.shared_data_dir = rime::path(shared);
        deployer.user_data_dir = rime::path(user);
        deployer.prebuilt_data_dir = rime::path(shared) / "build";
        deployer.staging_dir = rime::path(staging);
        rime::LoadModules(rime::kDeployerModules);
        rime::WorkspaceUpdate update;
        return update.Run(&deployer);
    });
}

bool vime_opencc_build_dictionary(const char *text, const char *binary) {
    return guarded([&] {
        opencc::ConvertDictionary(text, binary, "text", "ocd2");
        return true;
    });
}

void vime_rime_set_learning_filter(VimeRimeLearningFilter filter) {
    vime_rime_learning_filter = filter;
}

VimeRimeSession vime_rime_create_session(void) {
    VimeRimeSession session = 0;
    guarded([&] {
        session = api()->create_session();
        if (auto owner = rime::Service::instance().GetSession(session)) {
            owner->context()->commit_notifier().connect(
                [session](rime::Context *ctx) { record_commit(session, ctx); });
        }
        return true;
    });
    return session;
}

void vime_rime_destroy_session(VimeRimeSession session) {
    {
        std::lock_guard<std::mutex> lock(commit_lock);
        last_commits.erase(session);
    }
    guarded([&] { return bool(api()->destroy_session(session)); });
}

void vime_rime_destroy_all_sessions(void) {
    {
        std::lock_guard<std::mutex> lock(commit_lock);
        last_commits.clear();
    }
    guarded([] {
        rime::Service::instance().CleanupAllSessions();
        return true;
    });
}

bool vime_rime_select_schema(VimeRimeSession session, const char *schema) {
    return guarded([&] { return bool(api()->select_schema(session, schema)); });
}

bool vime_rime_process_key(VimeRimeSession session, int32_t keycode, int32_t mask) {
    return guarded([&] { return bool(api()->process_key(session, keycode, mask)); });
}

bool vime_rime_select_candidate(VimeRimeSession session, size_t index) {
    return guarded([&] { return bool(api()->select_candidate(session, index)); });
}

struct VimeRimeChoices {
    struct Choice {
        size_t start, end, menu_end, index, count;
        std::string genuine;
    };
    std::string input;
    std::vector<Choice> segments;
};

VimeRimeChoices *vime_rime_save_choices(VimeRimeSession session) {
    std::unique_ptr<VimeRimeChoices> saved;
    const bool ok = guarded([&] {
        auto owner = rime::Service::instance().GetSession(session);
        auto *ctx = owner ? owner->context() : nullptr;
        if (!ctx || !ctx->composition().GetConfirmedPosition()) return false;
        saved = std::make_unique<VimeRimeChoices>();
        saved->input = ctx->input();
        for (const auto &seg : ctx->composition()) {
            if (seg.status < rime::Segment::kSelected || seg.end >= saved->input.size()) break;
            auto candidate = seg.GetSelectedCandidate();
            if (!candidate || !seg.menu) break;
            auto genuine = rime::Candidate::GetGenuineCandidate(candidate);
            if (!genuine) break;
            saved->segments.push_back({seg.start, seg.end, seg.start + seg.length,
                                       seg.selected_index, seg.menu->candidate_count(), genuine->text()});
        }
        return !saved->segments.empty();
    });
    return ok ? saved.release() : nullptr;
}

void vime_rime_free_choices(VimeRimeChoices *choices) { delete choices; }

bool vime_rime_restore_choices(VimeRimeSession session, const VimeRimeChoices *choices) {
    return guarded([&] {
        auto owner = rime::Service::instance().GetSession(session);
        auto *ctx = owner ? owner->context() : nullptr;
        if (!ctx || !choices || ctx->input() != choices->input) return false;
        // Recreate the menu that was visible at each selection. Segment::Close
        // shortens a partial selection, but length retains its original span.
        for (const auto &part : choices->segments) {
            ctx->set_caret_pos(part.menu_end);
            if (!ctx->HasMenu()) return false;
            const auto &seg = ctx->composition().back();
            if (seg.start != part.start || seg.end < part.end || part.end >= ctx->input().size())
                return false;
            auto matches = [&](size_t index) {
                auto candidate = seg.GetCandidateAt(index);
                if (!candidate || candidate->end() != part.end) return false;
                auto genuine = rime::Candidate::GetGenuineCandidate(candidate);
                return genuine && genuine->text() == part.genuine;
            };
            // Dictionary order can change between sessions. Never select by
            // rank alone or replay a final segment (which would commit).
            size_t index = part.index;
            if (!matches(index)) {
                index = 0;
                while (index < part.count && !matches(index)) ++index;
                if (index == part.count) return false;
            }
            if (!ctx->Select(index)) return false;
        }
        return true;
    });
}


bool vime_rime_set_input(VimeRimeSession session, const char *input) {
    return guarded([&] { return bool(api()->set_input(session, input)); });
}

void vime_rime_set_caret(VimeRimeSession session, size_t position) {
    guarded([&] { api()->set_caret_pos(session, position); return true; });
}

void vime_rime_clear(VimeRimeSession session) {
    guarded([&] { api()->clear_composition(session); return true; });
}

bool vime_rime_commit_composition(VimeRimeSession session) {
    return guarded([&] { return bool(api()->commit_composition(session)); });
}

bool vime_rime_is_composing(VimeRimeSession session) {
    return guarded([&] {
        const char *input = api()->get_input(session);
        return input && *input;
    });
}

bool vime_rime_commit_full_code(VimeRimeSession session, int32_t length, const char *alphabet) {
    return guarded([&] {
        auto owner = rime::Service::instance().GetSession(session);
        rime::Context *ctx = owner ? owner->context() : nullptr;
        if (!ctx || !alphabet || length <= 0 || !ctx->HasMenu()) return false;
        const std::string &input = ctx->input();
        if (input.length() != size_t(length) || input.find_first_not_of(alphabet) != std::string::npos) return false;
        // A word of the table, not a sentence pieced together from shorter codes.
        auto selected = ctx->GetSelectedCandidate();
        if (!selected) return false;
        const std::string &type = rime::Candidate::GetGenuineCandidate(selected)->type();
        if (type != "table" && type != "user_table") return false;
        // Selecting the last segment commits the composition (the engine's OnSelect).
        return ctx->ConfirmCurrentSelection() && ctx->input().empty();
    });
}

void vime_rime_set_option(VimeRimeSession session, const char *option, bool value) {
    guarded([&] { api()->set_option(session, option, value); return true; });
}

enum class SnapshotMode { Full, Preview, Lookup };

static VimeRimeSnapshot read_snapshot(VimeRimeSession session, int32_t candidateLimit, SnapshotMode mode) {
    VimeRimeSnapshot snapshot = {};
    snapshot.highlighted = -1;
    guarded([&] {
        RIME_STRUCT(RimeCommit, commit);
        if (mode != SnapshotMode::Preview && api()->get_commit(session, &commit)) {
            if (mode == SnapshotMode::Full) snapshot.commit = copy(commit.text);
            std::lock_guard<std::mutex> lock(commit_lock);
            auto last = last_commits.find(session);
            if (mode == SnapshotMode::Full && last != last_commits.end() && commit.text && last->second.text == commit.text
                && !last->second.word.empty()) {
                snapshot.commitWord = copy(last->second.word.c_str());
                // Table words (仓颉, 速成) may carry no code; they are continued by text.
                if (!last->second.code.empty()) snapshot.commitCode = copy(join(last->second.code).c_str());
            }
            if (last != last_commits.end()) last_commits.erase(last);
            api()->free_commit(&commit);
        }
        auto owner = rime::Service::instance().GetSession(session);
        auto *ctx = owner ? owner->context() : nullptr;
        if (!ctx) return true;
        if (mode == SnapshotMode::Lookup) {
            // Completion filtering needs the preedit. Avoid building a second,
            // disposable page of C candidates through RimeGetContext.
            if (ctx->IsComposing()) {
                const auto preedit = ctx->GetPreedit();
                if (!preedit.text.empty()) snapshot.preedit = copy(preedit.text.c_str());
            }
        } else {
            RIME_STRUCT(RimeContext, context);
            if (!api()->get_context(session, &context)) return true;
            if (context.composition.length > 0) {
                snapshot.input = copy(api()->get_input(session));
                snapshot.preedit = copy(context.composition.preedit);
                snapshot.cursor = context.composition.cursor_pos;
                snapshot.selectionStart = context.composition.sel_start;
                snapshot.selectionEnd = context.composition.sel_end;
                snapshot.inputCaret = int32_t(api()->get_caret_pos(session));
            }
            snapshot.pageSize = context.menu.page_size;
            if (context.menu.num_candidates > 0)
                snapshot.highlighted = context.menu.page_no * context.menu.page_size
                    + context.menu.highlighted_candidate_index;
            api()->free_context(&context);
        }

        if (candidateLimit <= 0) return true;
        snapshot.candidates = static_cast<VimeRimeCandidate *>(
            std::calloc(size_t(candidateLimit), sizeof(VimeRimeCandidate)));
        if (!snapshot.candidates) return true;
        // Read each menu entry once. The public snapshot still owns its strings
        // even if a later key replaces the menu before the client frees it.
        auto menu = ctx->HasMenu() ? ctx->composition().back().menu : nullptr;
        const auto inputLength = ctx->input().length();
        while (menu && snapshot.candidateCount < candidateLimit) {
            auto candidate = menu->GetCandidateAt(size_t(snapshot.candidateCount));
            if (!candidate) break;
            auto genuine = rime::Candidate::GetGenuineCandidate(candidate);
            const auto text = candidate->text();
            const auto comment = candidate->comment();
            auto &out = snapshot.candidates[snapshot.candidateCount++];
            out.text = copy(text.c_str());
            if (!comment.empty()) out.comment = copy(comment.c_str());
            out.completion = genuine->type() == "completion";
            out.userPhrase = genuine->type() == "user_phrase" || genuine->type() == "user_table";
            // An imported word not yet typed here is no learned word to protect.
            if (auto phrase = std::dynamic_pointer_cast<rime::Phrase>(genuine); phrase && phrase->entry().imported)
                out.userPhrase = false;
            out.coversInput = candidate->end() >= inputLength;
            out.sentence = genuine->type() == "sentence";
            out.quality = genuine->quality();
            if (auto phrase = std::dynamic_pointer_cast<rime::Phrase>(genuine)) out.correction = phrase->correction();
            if (genuine != candidate) {
                const auto original = genuine->text();
                if (original != text) out.genuine = copy(original.c_str());
            }
        }
        return true;
    });
    return snapshot;
}

VimeRimeSnapshot vime_rime_snapshot(VimeRimeSession session, int32_t candidateLimit) {
    return read_snapshot(session, candidateLimit, SnapshotMode::Full);
}

VimeRimeSnapshot vime_rime_lookup_snapshot(VimeRimeSession session, int32_t candidateLimit) {
    return read_snapshot(session, candidateLimit, SnapshotMode::Lookup);
}

VimeRimeSnapshot vime_rime_preview_initials(VimeRimeSession session, const char *spelling, int32_t limit) {
    VimeRimeSnapshot result = {};
    guarded([&] {
        auto owner = rime::Service::instance().GetSession(session);
        auto *ctx = owner ? owner->context() : nullptr;
        if (!ctx || !spelling || limit <= 0) return false;
        const auto& input = ctx->input();
        if (input.size() < 2 || input.size() > 4 || ctx->caret_pos() != input.size() ||
            ctx->composition().GetConfirmedPosition() != 0) return false;
        std::string expected;
        for (char digit : input) {
            if (digit < '2' || digit > '9') return false;
            if (!expected.empty()) expected += '\'';
            expected += digit;
        }
        if (expected != spelling) return false;
        rime::Context::Preview preview(*ctx);
        ctx->set_input(spelling);
        result = read_snapshot(session, limit, SnapshotMode::Preview);
        return true;
    });
    return result;
}

void vime_rime_snapshot_free(VimeRimeSnapshot *snapshot) {
    if (!snapshot) return;
    std::free(snapshot->input);
    std::free(snapshot->preedit);
    std::free(snapshot->commit);
    for (int32_t i = 0; i < snapshot->candidateCount; ++i) {
        std::free(snapshot->candidates[i].text);
        std::free(snapshot->candidates[i].comment);
        std::free(snapshot->candidates[i].genuine);
    }
    std::free(snapshot->candidates);
    std::free(snapshot->commitWord);
    std::free(snapshot->commitCode);
    *snapshot = {};
}

namespace {

/// Phrases continuing `head`, spelled by any of `prefixes`, likeliest first.
VimeRimeContinuations collect_continuations(rime::Table *table, const std::vector<Syllables> &prefixes,
                                            const std::string &head, int32_t limit, const std::string &opencc) {
    VimeRimeContinuations result = {};
    size_t headLength = utf8_length(head);
    std::vector<Continuation> found;
    for (const auto &prefix : prefixes)
        append_continuations(table, prefix, found);
    std::stable_sort(found.begin(), found.end(),
                     [](const Continuation &a, const Continuation &b) { return a.entry->weight > b.entry->weight; });
    result.items = static_cast<VimeRimeContinuation *>(std::calloc(size_t(limit), sizeof(VimeRimeContinuation)));
    if (!result.items) return result;
    std::vector<std::string> seen;
    for (const auto &item : found) {
        if (result.count >= limit) break;
        std::string text = table->GetEntryText(*item.entry);
        // The same syllables can spell other words, such as 惊天 for 今天.
        if (text.size() <= head.size() || text.compare(0, head.size(), head) != 0) continue;
        std::string rest = text.substr(head.size());
        if (std::find(seen.begin(), seen.end(), rest) != seen.end()) continue;
        seen.push_back(rest);
        std::string shown = rest;
        if (!opencc.empty()) {
            std::string converted = to_traditional(opencc, text);
            shown = utf8_length(converted) == utf8_length(text) ? utf8_drop(converted, headLength) : to_traditional(opencc, rest);
        }
        VimeRimeContinuation &out = result.items[result.count++];
        out.text = copy(shown.c_str());
        out.genuine = copy(rest.c_str());
        out.code = copy(join(item.remaining(headLength)).c_str());
    }
    return result;
}

/// The session's primary table (its translator's dictionary), or nullptr.
rime::Table *primary_table(VimeRimeSession session, rime::the<rime::Dictionary> &holder) {
    auto owner = rime::Service::instance().GetSession(session);
    if (!owner || !owner->schema()) return nullptr;
    rime::Ticket ticket(owner->schema(), "translator");
    auto *component = rime::Dictionary::Require("dictionary");
    if (!component) return nullptr;
    holder.reset(component->Create(ticket));
    if (!holder || !holder->Load()) return nullptr;
    return holder->primary_table().get();
}

/// Syllables of each single character in `table`, read once per table.
const std::unordered_map<std::string, Syllables> &readings_of(rime::Table *table) {
    auto *metadata = table->metadata();
    uint32_t checksum = metadata ? metadata->dict_file_checksum : 0;
    if (checksum != readings_checksum || character_syllables.empty()) {
        character_syllables.clear();
        readings_checksum = checksum;
        const int count = metadata ? static_cast<int>(metadata->num_syllables) : 0;
        for (int id = 0; id < count; ++id)
            for (rime::TableAccessor words = table->QueryWords(id); !words.exhausted(); words.Next()) {
                std::string text = table->GetEntryText(*words.entry());
                if (utf8_length(text) == 1) character_syllables[text].push_back(id);
            }
    }
    return character_syllables;
}

}  // namespace

VimeRimeContinuations vime_rime_continuations(VimeRimeSession session, const char *word, const char *code,
                                              int32_t limit, const char *opencc_config) {
    VimeRimeContinuations result = {};
    if (!word || !*word || limit <= 0) return result;
    std::string opencc = valid_opencc_config_name(opencc_config) ? opencc_config : "";
    guarded([&] {
        rime::the<rime::Dictionary> dictionary;
        rime::Table *table = primary_table(session, dictionary);
        if (!table) return false;
        result = collect_continuations(table, {split(code)}, word, limit, opencc);
        return true;
    });
    return result;
}

VimeRimeContinuations vime_rime_text_continuations(VimeRimeSession session, const char *word,
                                                   int32_t limit, const char *opencc_config) {
    VimeRimeContinuations result = {};
    if (!word || !*word || limit <= 0) return result;
    std::string opencc = valid_opencc_config_name(opencc_config) ? opencc_config : "";
    guarded([&] {
        rime::the<rime::Dictionary> dictionary;
        rime::Table *table = primary_table(session, dictionary);
        if (!table) return false;
        std::string head(word);
        std::vector<Syllables> prefixes{{}};
        {
            std::lock_guard<std::mutex> lock(readings_lock);
            const auto &readings = readings_of(table);
            size_t i = 0;
            while (i < head.size()) {
                size_t next = i + 1;
                while (next < head.size() && (head[next] & 0xC0) == 0x80) ++next;
                auto found = readings.find(head.substr(i, next - i));
                if (found == readings.end()) return false;
                std::vector<Syllables> extended;
                for (const auto &prefix : prefixes)
                    for (auto id : found->second) {
                        // Polyphonic words multiply: keep the first few spellings.
                        if (extended.size() >= kMaxTextSpellings) break;
                        Syllables longer = prefix;
                        longer.push_back(id);
                        extended.push_back(std::move(longer));
                    }
                prefixes.swap(extended);
                i = next;
            }
        }
        result = collect_continuations(table, prefixes, head, limit, opencc);
        return true;
    });
    return result;
}

char *vime_rime_english_word(VimeRimeSession session, const char *code) {
    if (!code || !*code) return nullptr;
    std::string word;
    guarded([&] {
        auto owner = rime::Service::instance().GetSession(session);
        auto *component = rime::Dictionary::Require("dictionary");
        if (!owner || !owner->schema() || !component) return false;
        rime::Ticket ticket(owner->schema(), "english");
        rime::the<rime::Dictionary> dictionary(component->Create(ticket));
        if (!dictionary || !dictionary->Load()) return false;
        rime::DictEntryIterator entries;
        dictionary->LookupWords(&entries, code, false);
        if (entries.exhausted()) return false;
        word = entries.Peek()->text;
        return true;
    });
    return word.empty() ? nullptr : copy(word.c_str());
}

void vime_rime_continuations_free(VimeRimeContinuations *continuations) {
    if (!continuations) return;
    for (int32_t i = 0; i < continuations->count; ++i) {
        std::free(continuations->items[i].text);
        std::free(continuations->items[i].genuine);
        std::free(continuations->items[i].code);
    }
    std::free(continuations->items);
    *continuations = {};
}

char *vime_rime_character_readings(const char *table) {
    if (!table) return nullptr;
    try {
        rime::Table source{rime::path(table)};
        if (!source.Load() || !source.metadata()) return nullptr;
        std::string lines;
        const int count = static_cast<int>(source.metadata()->num_syllables);
        for (int id = 0; id < count; ++id) {
            const std::string syllable = source.GetSyllableById(id);
            for (rime::TableAccessor words = source.QueryWords(id); !words.exhausted(); words.Next()) {
                const std::string text = source.GetEntryText(*words.entry());
                // One UTF-8 scalar: a lead byte followed only by continuation bytes.
                if (text.empty() || std::any_of(text.begin() + 1, text.end(),
                        [](char c) { return (static_cast<unsigned char>(c) & 0xC0) != 0x80; })) continue;
                char weight[32];
                std::snprintf(weight, sizeof weight, "%.4f", static_cast<double>(words.entry()->weight));
                lines += text;
                lines += '\t';
                lines += syllable;
                lines += '\t';
                lines += weight;
                lines += '\n';
            }
        }
        return copy(lines.c_str());
    } catch (...) {
        return nullptr;
    }
}

void vime_rime_opencc_set_shared_data(const char *shared) {
    if (!shared || !*shared) return;
    std::lock_guard<std::mutex> lock(opencc_lock);
    if (!opencc_shared_dir.empty()) return;
    opencc_shared_dir = shared;
}

char *vime_rime_opencc_convert(const char *config, const char *text) {
    if (!valid_opencc_config_name(config) || !text) return nullptr;
    try {
        std::string result;
        if (!convert_with_opencc(config, text, &result)) return nullptr;
        return copy(result.c_str());
    } catch (...) {
        return nullptr;
    }
}

char *vime_rime_schema_opencc_config(VimeRimeSession session, const char *name_space) {
    if (!session) return nullptr;
    try {
        auto owner = rime::Service::instance().GetSession(session);
        if (!owner || !owner->schema() || !owner->schema()->config()) return nullptr;
        std::string config;
        std::string key = std::string(name_space && *name_space ? name_space : "simplifier") + "/opencc_config";
        if (!owner->schema()->config()->GetString(key, &config) || config.empty()) {
            return nullptr;
        }
        return copy(config.c_str());
    } catch (...) {
        return nullptr;
    }
}

char *vime_rime_correction_path(VimeRimeSession session, int32_t index) {
    char *result = nullptr;
    guarded([&] {
        auto owner = rime::Service::instance().GetSession(session);
        auto *ctx = owner ? owner->context() : nullptr;
        auto menu = ctx && ctx->HasMenu() ? ctx->composition().back().menu : nullptr;
        if (!menu || index < 0 || size_t(index) >= menu->candidate_count()) return false;
        auto candidate = menu->GetCandidateAt(size_t(index));
        if (!candidate) return false;
        auto phrase = std::dynamic_pointer_cast<rime::Phrase>(
            rime::Candidate::GetGenuineCandidate(candidate));
        if (!phrase) return false;
        auto trace = phrase->correction_path();
        if (!trace.empty()) result = copy(trace.c_str());
        return true;
    });
    return result;
}

void vime_rime_string_free(char *text) { std::free(text); }

static int32_t exportWords(const char *database, const char *name, const char *text, bool backup) {
    if (!database || !name || !text) return -1;
    try {
        rime::UserDbWrapper<rime::LevelDb> db{rime::path(database), name};
        if (!db.OpenReadOnly()) return -1;
        int32_t count = -1;
        if (rime::UserDbHelper(&db).IsUserDb()) {
            rime::TsvWriter writer(rime::path(text), [backup](const std::string& key,
                    const std::string& value, rime::Tsv* row) {
                if (!rime::TableDb::format.formatter(key, value, row)) return false;
                if (backup && rime::UserDbValue(value).tick > 0)
                    row->push_back("vime-learned");
                return true;
            });
            writer.file_description = "Rime user dictionary export";
            rime::DbSource source(&db);
            count = writer << source;
        }
        db.Close();
        return count;
    } catch (...) {
        return -1;
    }
}

int32_t vime_rime_userdb_export(const char *database, const char *name, const char *text) {
    return exportWords(database, name, text, false);
}

int32_t vime_rime_userdb_backup(const char *database, const char *name, const char *text) {
    return exportWords(database, name, text, true);
}

class BackupImporter final : public rime::UserDbImporter {
public:
    using UserDbImporter::UserDbImporter;
    bool failed = false;
    bool Put(const std::string& key, const std::string& value) override {
        // TsvReader continues after a failed write. Keep the pending batch
        // for idempotent retry rather than reporting partial success.
        if (failed || !UserDbImporter::Put(key, value) ||
            (rime::UserDbValue(value).tick && !restoreProvenance(key))) {
            failed = true;
            return false;
        }
        return true;
    }

private:
    bool restoreProvenance(const std::string& key) {
        std::string merged;
        if (!db_->Fetch(key, &merged)) return false;
        rime::UserDbValue word(merged);
        if (word.tick || word.commits <= 0) return true;
        // Preserve provenance without importing another database's clock.
        word.tick = 1;
        std::string tick;
        if ((!db_->MetaFetch("/tick", &tick) || tick == "0") && !db_->MetaUpdate("/tick", "1"))
            return false;
        return db_->Update(key, word.Pack());
    }
};

static int32_t importWords(const char *database, const char *name, const char *text, bool restore) {
    if (!database || !name || !text) return -1;
    try {
        rime::UserDbWrapper<rime::LevelDb> db{rime::path(database), name};
        if (!db.Open()) return -1;
        int32_t count = -1;
        if (rime::UserDbHelper(&db).IsUserDb()) {
            rime::TsvReader reader(rime::path(text), [restore](const rime::Tsv& row,
                    std::string* key, std::string* value) {
                if (!rime::TableDb::format.parser(row, key, value)) return false;
                if (restore && row.size() == 4 && row[3] == "vime-learned") {
                    rime::UserDbValue word(*value);
                    if (word.commits > 0) word.tick = 1;
                    *value = word.Pack();
                }
                return true;
            });
            if (restore) {
                BackupImporter importer(&db);
                count = reader >> importer;
                if (importer.failed || !reader.read_complete()) count = -1;
            } else {
                rime::UserDbImporter importer(&db);
                count = reader >> importer;
            }
        }
        db.Close();
        return count;
    } catch (...) {
        return -1;
    }
}

int32_t vime_rime_userdb_import(const char *database, const char *name, const char *text) {
    return importWords(database, name, text, false);
}

int32_t vime_rime_userdb_restore(const char *database, const char *name, const char *text) {
    return importWords(database, name, text, true);
}
