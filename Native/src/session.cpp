#include "dictionary.hpp"
#include <algorithm>
#include <atomic>
#include <memory>
#include <tuple>

namespace {
using namespace vime;
constexpr size_t beam = 8;
std::atomic<uint64_t> next_revision{1};

struct Path {
    uint32_t cost;
    std::string text;
    std::string reading;

    bool operator<(const Path &rhs) const {
        return std::tie(cost, text, reading) < std::tie(rhs.cost, rhs.text, rhs.reading);
    }
};

struct Frame {
    bool separator;
    size_t byte_end;
    std::vector<Path> paths;

    void offer(const Path &prefix, const Word &word) {
        const uint32_t cost = prefix.cost + word.cost;
        if (paths.size() == beam && paths.back().cost < cost) return;
        Path path{cost, prefix.text, prefix.reading};
        path.text += word.text;
        if (!path.reading.empty()) path.reading += ' ';
        path.reading += word.reading;
        const auto same = std::find_if(paths.begin(), paths.end(), [&](const Path &p) {
            return p.text == path.text && p.reading == path.reading;
        });
        if (same != paths.end()) {
            if (same->cost <= cost) return;
            paths.erase(same);
        }
        paths.insert(std::lower_bound(paths.begin(), paths.end(), path), std::move(path));
        if (paths.size() > beam) paths.pop_back();
    }
};

struct Composition {
    std::string raw;
    std::string locked;
    size_t lock_position = 0;
    // Frame zero is the empty path. Each subsequent frame consumes one scalar.
    std::vector<Frame> frames{{0, 0, {{0, "", ""}}}};

    size_t size() const { return frames.size() - 1; }
    size_t before_separator(size_t n) const {
        return n && frames[n].separator ? n - 1 : n;
    }

    void extend(const Dictionary &dictionary, uint32_t language, char32_t key) {
        const size_t width = key < 128 ? 1 : key < 0x800 ? 2 : key < 0x10000 ? 3 : 4;
        frames.push_back({separator(language, key), frames.back().byte_end + width, {}});
        if (frames.back().separator) return;
        uint64_t required = 0;
        size_t letters = 0;
        char keys[4 * max_reading];
        auto begin = std::end(keys);
        for (size_t i = size(); i > 0 && letters < max_reading; --i) {
            if (frames[i].separator) {
                required |= uint64_t{1} << letters;
                continue;
            }
            ++letters;
            const auto bytes = frames[i].byte_end - frames[i - 1].byte_end;
            begin -= bytes;
            raw.copy(begin, bytes, frames[i - 1].byte_end);
            const auto &prefixes = frames[before_separator(i - 1)].paths;
            if (prefixes.empty()) continue;
            dictionary.lookup(language, {begin, size_t(std::end(keys) - begin)}, false, false,
                              [&](const Word &word) {
                auto &paths = frames.back().paths;
                if (paths.size() == beam && word.cost + prefixes.front().cost > paths.back().cost)
                    return false;
                if (i == 1 && !locked.empty() &&
                    word.reading.substr(0, word.reading.find(' ')) != locked) return true;
                if ((required & word.breaks) == required)
                    for (const auto &prefix : prefixes) frames.back().offer(prefix, word);
                return true;
            });
        }
    }

    vime_status append(const Dictionary &dictionary, uint32_t language, std::string_view text) {
        if (text.empty() || text.size() > 4 * max_input) return VIME_INVALID_INPUT;
        std::u32string keys;
        if (!decode(text, keys) || size() + keys.size() > max_input) return VIME_INVALID_INPUT;
        bool boundary = !size() || frames.back().separator;
        for (char32_t c : keys) {
            const bool mark = separator(language, c);
            if (mark ? boundary : !is_key(language, c)) return VIME_INVALID_INPUT;
            boundary = mark;
        }
        const size_t old = frames.size();
        const size_t length = raw.size();
        try {
            raw.append(text);
            for (auto key : keys) extend(dictionary, language, key);
        } catch (...) {
            raw.resize(length);
            frames.resize(old);
            throw;
        }
        return VIME_OK;
    }
};

// Never let C++ allocation failures cross the C boundary.
template<class F> vime_status guarded(F f) noexcept {
    try { return f(); }
    catch (const std::bad_alloc &) { return VIME_NO_MEMORY; }
    catch (...) { return VIME_INVALID_ARGUMENT; }
}
} // namespace

struct vime_dictionary {
    std::shared_ptr<const vime::Dictionary> data;
};

struct vime_session {
    std::shared_ptr<const vime::Dictionary> dictionary;
    uint32_t language;
    Composition composition;
    uint64_t revision = next_revision.fetch_add(1);
    uint32_t range = 0;
    std::string commit;

    std::vector<std::string> syllables() const {
        std::vector<std::string> result;
        if (language != VIME_NINE_KEY && language != VIME_ZH) return result;
        std::string_view input = composition.raw;
        const size_t end = std::min<size_t>(6, input.substr(0, input.find("'")).size());
        for (size_t n = end; n > 0; --n) {
            dictionary->lookup(language, input.substr(0, n), false, false, [&](const Word &word) {
                if (word.reading.find(' ') == word.reading.npos &&
                    std::find(result.begin(), result.end(), word.reading) == result.end())
                    result.emplace_back(word.reading);
                return true;
            });
        }
        return result;
    }

    vime_status lock(std::string_view reading) {
        Composition next;
        next.locked = reading;
        next.lock_position = composition.size();
        const auto status = next.append(*dictionary, language, composition.raw);
        if (status != VIME_OK) return status;
        composition = std::move(next);
        changed();
        return VIME_OK;
    }

    void changed(uint32_t limit = 0) {
        revision = next_revision.fetch_add(1);
        range = limit;
    }

    // Visit complete paths before prefix conversions. A trailing apostrophe
    // belongs to the consumed prefix, never to the next preedit.
    template<class F> void visit(F callback) const {
        const size_t end = range ? range : composition.size();
        for (size_t i = composition.before_separator(end); i; --i) {
            const auto &paths = composition.frames[i].paths;
            const bool separator = i < composition.size() && composition.frames[i + 1].separator;
            if (!paths.empty() && callback(paths, uint32_t(i + separator))) return;
            if (range) return;
        }
    }

    const Path *locate(uint32_t index, uint32_t &consumed) const {
        const Path *found = nullptr;
        visit([&](const auto &paths, uint32_t n) {
            if (index < paths.size()) {
                consumed = n;
                found = &paths[index];
                return true;
            }
            index -= uint32_t(paths.size());
            return false;
        });
        return found;
    }
};

extern "C" {
uint32_t vime_abi_version() { return VIME_ABI_VERSION; }

vime_status vime_dictionary_open(const uint8_t *bytes, size_t size, vime_dictionary **out) {
    if (!out) return VIME_INVALID_ARGUMENT;
    *out = nullptr;
    if (!bytes) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        auto dictionary = std::make_shared<vime::Dictionary>();
        if (!dictionary->load({bytes, size})) return VIME_BAD_DICTIONARY;
        *out = new vime_dictionary{std::move(dictionary)};
        return VIME_OK;
    });
}

vime_status vime_dictionary_map(const char *path, vime_dictionary **out) {
    if (!out) return VIME_INVALID_ARGUMENT;
    *out = nullptr;
    if (!path) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        auto dictionary = std::make_shared<vime::Dictionary>();
        if (!dictionary->map_file(path)) return VIME_BAD_DICTIONARY;
        *out = new vime_dictionary{std::move(dictionary)};
        return VIME_OK;
    });
}

vime_status vime_lookup(const vime_dictionary *dictionary, uint32_t language, const char *surface,
                        int32_t continuations, uint32_t limit, vime_word_callback callback, void *context) {
    if (!dictionary || !surface || !*surface || !callback || !language ||
        language >= std::size(vime::language_names) || !limit || limit > 256) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        const std::string_view query(surface);
        std::u32string decoded;
        if (query.size() > 255 || !decode(query, decoded)) return VIME_INVALID_INPUT;
        std::vector<Word> best;
        dictionary->data->lookup(language, query, true, continuations, [&](const Word &word) {
            if (continuations && word.text == query) return true;
            const auto pos = std::upper_bound(best.begin(), best.end(), word.cost,
                [](uint32_t cost, const Word &w) { return cost < w.cost; });
            if (pos != best.end() || best.size() < limit) {
                best.insert(pos, word);
                if (best.size() > limit) best.pop_back();
            }
            return true;
        });
        for (const Word &word : best) {
            const auto text = continuations ? word.text.substr(query.size()) : word.text;
            callback(context, std::string(text).c_str(), std::string(word.reading).c_str(), word.cost);
        }
        return VIME_OK;
    });
}

void vime_dictionary_close(vime_dictionary *dictionary) { delete dictionary; }

vime_status vime_session_create(const vime_dictionary *dictionary, uint32_t language,
                                vime_session **out) {
    if (!out) return VIME_INVALID_ARGUMENT;
    *out = nullptr;
    if (!dictionary || (!language || language >= std::size(vime::language_names))) return VIME_INVALID_ARGUMENT;
    return guarded([&] {
        auto session = std::make_unique<vime_session>();
        session->dictionary = dictionary->data;
        session->language = language;
        *out = session.release();
        return VIME_OK;
    });
}

void vime_session_destroy(vime_session *session) { delete session; }

void vime_reset(vime_session *session) {
    if (!session) return;
    session->composition.frames.resize(1);
    session->composition.raw.clear();
    session->composition.locked.clear();
    session->commit.clear();
    session->changed();
}

const char *vime_preedit(const vime_session *session) {
    return session ? session->composition.raw.c_str() : nullptr;
}

vime_status vime_type(vime_session *session, const char *keys, size_t length) {
    if (!session || !keys) return VIME_INVALID_ARGUMENT;
    return guarded([&] {
        auto status = session->composition.append(*session->dictionary, session->language, {keys, length});
        if (status == VIME_OK) session->changed();
        return status;
    });
}

vime_status vime_backspace(vime_session *session) {
    if (!session) return VIME_INVALID_ARGUMENT;
    auto &buffer = session->composition;
    if (!buffer.size()) return VIME_OUT_OF_RANGE;
    if (!buffer.locked.empty() && buffer.size() == buffer.lock_position)
        return guarded([&] { return session->lock({}); });
    buffer.frames.pop_back();
    buffer.raw.resize(buffer.frames.back().byte_end);
    session->changed();
    return VIME_OK;
}

vime_status vime_set_range(vime_session *session, uint32_t count) {
    if (!session) return VIME_INVALID_ARGUMENT;
    if (count > session->composition.size()) return VIME_OUT_OF_RANGE;
    if (count != session->range) session->changed(count);
    return VIME_OK;
}

vime_status vime_syllables(const vime_session *session, vime_word_callback callback, void *context) {
    if (!session || !callback) return VIME_INVALID_ARGUMENT;
    return guarded([&] {
        for (const auto &value : session->syllables()) callback(context, value.c_str(), value.c_str(), 0);
        return VIME_OK;
    });
}

vime_status vime_lock_syllable(vime_session *session, const char *reading) {
    if (!session || !reading || !*reading) return VIME_INVALID_ARGUMENT;
    return guarded([&]() -> vime_status {
        const auto options = session->syllables();
        if (std::find(options.begin(), options.end(), reading) == options.end()) return VIME_INVALID_INPUT;
        return session->lock(reading);
    });
}

const char *vime_locked_syllable(const vime_session *session) {
    if (!session || session->composition.locked.empty()) return nullptr;
    return session->composition.locked.c_str();
}

uint32_t vime_candidate_count(const vime_session *session) {
    if (!session) return 0;
    uint32_t count = 0;
    session->visit([&](const auto &paths, uint32_t) {
        count += uint32_t(paths.size());
        return false;
    });
    return count;
}

vime_status vime_candidate_at(const vime_session *session, uint32_t index, vime_candidate *out) {
    if (!out || !session) return VIME_INVALID_ARGUMENT;
    uint32_t consumed;
    const auto *path = session->locate(index, consumed);
    if (!path) return VIME_OUT_OF_RANGE;
    *out = {path->text.c_str(), path->reading.c_str(), consumed,
            path->cost, session->revision, index};
    return VIME_OK;
}

vime_status vime_select(vime_session *session, uint64_t revision, uint32_t index,
                        const char **commit) {
    if (!commit) return VIME_INVALID_ARGUMENT;
    *commit = nullptr;
    if (!session) return VIME_INVALID_ARGUMENT;
    if (session->revision != revision) return VIME_STALE;
    uint32_t consumed;
    const auto *path = session->locate(index, consumed);
    if (!path) return VIME_OUT_OF_RANGE;
    return guarded([&]() -> vime_status {
        const auto &old = session->composition;
        const auto remaining = std::string_view(old.raw).substr(old.frames[consumed].byte_end);
        Composition next;
        if (!remaining.empty()) {
            auto status = next.append(*session->dictionary, session->language, remaining);
            if (status != VIME_OK) return status;
        }
        session->commit = path->text;
        session->composition = std::move(next);
        session->changed();
        *commit = session->commit.c_str();
        return VIME_OK;
    });
}
}
