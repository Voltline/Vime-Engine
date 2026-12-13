#pragma once
#include "presentation.hpp"
#include "caret.hpp"

namespace vime {
// Android sends a fresh, bounded document window after applying each edit.
// Continue the gesture only if that window agrees with the predicted suffix.
struct Deletion {
    std::shared_ptr<DeleteHistory> composition;
    std::string document, before, after;
    std::vector<std::string> clusters;
    bool active = false, clipped = false;
    size_t removed = 0;

    void observe(std::string id, std::string left, std::string right) {
        if (composition && document.empty()) { document = id; after = right; }
        bool matches = clipped ? left.ends_with(before) : left == before;
        if (id != document || after != right || (active && !composition && !matches)) *this = {};
        document = std::move(id);
        after = std::move(right);
        if (!active) before = std::move(left);
    }
    void begin(vime_session *session, bool composing) {
        composition = composing ? begin_steps(session) : nullptr;
        removed = 0;
        clipped = utf16_length(before) >= 64;
        active = true;
    }

    template<class Edits>
    std::string step(vime_session *s, int value, Edits &edits) {
        if (!active) return {};
        if (composition) return delete_keys(s, *composition, value);
        if (value < 0) {
            auto count = std::min<size_t>(-int64_t(value), clusters.size() - removed);
            edits.remove(count);
            for (size_t i = 0; i < count; ++i) {
                const auto &part = clusters[clusters.size() - ++removed];
                before.resize(before.size() - part.size());
            }
        } else if (value > 0) {
            auto count = std::min<size_t>(value, removed);
            std::string restored;
            for (size_t i = 0; i < count; ++i) restored += clusters[clusters.size() - removed--];
            before += restored;
            edits.insert(restored);
        }
        std::string taken;
        for (size_t i = clusters.size() - removed; i < clusters.size(); ++i) taken += clusters[i];
        return taken;
    }
};
} // namespace vime
