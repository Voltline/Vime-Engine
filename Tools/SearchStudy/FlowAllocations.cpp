// Standalone macOS probe. Count only calls to the C++ allocation operators
// on this thread, excluding malloc/calloc and Swift allocations.
#include "VimeRime.h"
#include <filesystem>
#include <cstdlib>
#include <iostream>
#include <new>

static thread_local size_t calls;
void* operator new(size_t n) {
    ++calls;
    if (auto p = std::malloc(n ? n : 1)) return p;
    throw std::bad_alloc();
}
void* operator new[](size_t n) { return ::operator new(n); }
void operator delete(void* p) noexcept { std::free(p); }
void operator delete[](void* p) noexcept { std::free(p); }
void operator delete(void* p, size_t) noexcept { std::free(p); }
void operator delete[](void* p, size_t) noexcept { std::free(p); }

int main(int argc, char** argv) {
    if (argc != 3 || !std::filesystem::create_directory(argv[2]) ||
        !vime_rime_start(argv[1], argv[2])) return 1;
    auto session = vime_rime_create_session();
    if (!session || !vime_rime_select_schema(session, "vime_pinyin")) return 2;
    for (int pass = 0; pass < 3; ++pass) {
        size_t snapshots = 0, continuations = 0;
        int candidates = 0, suggestions = 0;
        for (const char* input : {"ni", "jin", "shui", "xuexi", "chifan", "mingtian", "tushuguan", "jintianwanshang"}) {
            if (!vime_rime_set_input(session, input)) return 3;
            calls = 0;
#ifdef BASELINE
            auto raw = vime_rime_snapshot(session, 8);
#else
            auto raw = vime_rime_lookup_snapshot(session, 8);
#endif
            snapshots += calls;
            candidates += raw.candidateCount;
            vime_rime_snapshot_free(&raw);
        }
        for (const char* word : {"茶", "今天", "学习", "时间", "图书馆", "水", "书", "去"}) {
            calls = 0;
            auto items = vime_rime_text_continuations(session, word, 16, nullptr);
            continuations += calls;
            suggestions += items.count;
            vime_rime_continuations_free(&items);
        }
        if (pass) std::cout << snapshots << " " << candidates << " " << continuations << " " << suggestions << "\n";
    }
    vime_rime_destroy_session(session);
    vime_rime_stop();
}
