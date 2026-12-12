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
    char32_t key;
    size_t byte_end;
    std::vector<Path> paths;

    void offer(const Path &prefix, const Word &word) {
        const uint32_t cost = prefix.cost + word.cost;
        if (paths.size() == beam && paths.back().cost < cost) return;
        Path path{cost, prefix.text + word.text, prefix.reading};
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
    // Frame zero is the empty path. Each subsequent frame consumes one scalar.
    std::vector<Frame> frames{{0, 0, {{0, "", ""}}}};

    size_t size() const { return frames.size() - 1; }
    size_t before_separator(size_t n) const {
        return n && frames[n].key == U'\'' ? n - 1 : n;
    }

    void extend(const Dictionary &dictionary, uint32_t language, char32_t key) {
        const size_t width = key < 128 ? 1 : 3; // ASCII or kana, validated before entry
        frames.push_back({key, frames.back().byte_end + width, {}});
        if (key == U'\'') return;
        uint32_t node = language - 1;
        uint64_t required = 0;
        size_t letters = 0;
        for (size_t i = size(); i > 0 && letters < max_reading; --i) {
            const auto c = frames[i].key;
            if (c == U'\'') {
                required |= uint64_t{1} << letters;
                continue;
            }
            ++letters;
            const auto &children = dictionary.nodes[node].children;
            const auto it = children.find(c);
            if (it == children.end()) break;
            node = it->second;
            const auto &prefixes = frames[before_separator(i - 1)].paths;
            if (prefixes.empty()) continue;
            for (const auto &word : dictionary.nodes[node].words) {
                if ((required & word.breaks) != required) continue;
                for (const auto &prefix : prefixes) frames.back().offer(prefix, word);
            }
        }
    }

    vime_status append(const Dictionary &dictionary, uint32_t language, std::string_view text) {
        if (text.empty() || text.size() > 4 * max_input) return VIME_INVALID_INPUT;
        std::u32string keys;
        if (!decode(text, keys) || size() + keys.size() > max_input) return VIME_INVALID_INPUT;
        auto previous = frames.back().key;
        for (char32_t c : keys) {
            const bool separator = language == VIME_ZH && c == U'\'' && previous && previous != U'\'';
            if (!separator && !is_key(language, c)) return VIME_INVALID_INPUT;
            previous = c;
        }
        const size_t old = frames.size();
        try {
            for (auto key : keys) extend(dictionary, language, key);
            raw.append(text);
        } catch (...) {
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
            const bool separator = i < composition.size() && composition.frames[i + 1].key == U'\'';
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

void vime_dictionary_close(vime_dictionary *dictionary) { delete dictionary; }

vime_status vime_session_create(const vime_dictionary *dictionary, uint32_t language,
                                vime_session **out) {
    if (!out) return VIME_INVALID_ARGUMENT;
    *out = nullptr;
    if (!dictionary || (language != VIME_ZH && language != VIME_JA)) return VIME_INVALID_ARGUMENT;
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
