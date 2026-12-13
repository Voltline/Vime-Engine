#pragma once
#include "host_scorer.hpp"
#include <android/looper.h>
#include <jni.h>
#include <sys/eventfd.h>
#include <unistd.h>
#include <condition_variable>
#include <mutex>
#include <optional>
#include <thread>

namespace vime {
// The worker never touches JNI or a session. The eventfd listener runs on
// the originating Android main looper and validates the revision there.
class AndroidRanker {
    struct Work {
        RankInput input;
        std::string root, context;
        uint64_t generation;
    };
    struct Reply {
        uint64_t generation;
        uint64_t revision;
        std::vector<int32_t> costs;
    };
    std::mutex mutex;
    std::condition_variable wake;
    std::optional<Work> next;
    std::optional<Reply> ready;
    uint64_t generation = 0;
    bool stop = false, clear = false, release = false;
    int signal = -1;
    ALooper *looper = nullptr;
    JavaVM *vm = nullptr;
    jclass engine = nullptr;
    jmethodID update = nullptr;
    std::thread worker;
    using Publish = jstring (*)(JNIEnv *, uint64_t, uint64_t, std::span<const int32_t>);
    Publish publish = nullptr;

    void run() {
        HostScorer scorer;
        for (;;) {
            std::unique_lock lock(mutex);
            wake.wait(lock, [&] { return stop || clear || next.has_value(); });
            if (stop) return;
            bool unload = release, reset = clear;
            clear = release = false;
            auto job = std::move(next);
            next.reset();
            lock.unlock();
            if (unload) scorer.release();
            else if (reset) scorer.reset();
            if (!job) continue;
            try {
                auto costs = scorer.score(job->root, job->input, job->context);
                lock.lock();
                if (job->generation != generation || next || costs.empty()) continue;
                ready = Reply{generation, job->input.revision, std::move(costs)};
                lock.unlock();
                while (eventfd_write(signal, 1) < 0 && errno == EINTR) {}
            } catch (...) {
                // The dictionary result remains usable if inference fails.
                scorer.release();
            }
        }
    }

    int deliver() {
        eventfd_t count;
        while (eventfd_read(signal, &count) < 0 && errno == EINTR) {}
        std::optional<Reply> reply;
        {
            std::lock_guard lock(mutex);
            reply = std::move(ready);
            ready.reset();
        }
        JNIEnv *env = nullptr;
        if (!reply || vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) return 1;
        if (auto frame = publish(env, reply->generation, reply->revision, reply->costs)) {
            env->CallStaticVoidMethod(engine, update, frame);
            env->DeleteLocalRef(frame);
        }
        return 1;
    }

    void detach() {
        if (looper) {
            if (signal >= 0) ALooper_removeFd(looper, signal);
            ALooper_release(looper);
            looper = nullptr;
        }
        if (signal >= 0) close(signal);
        signal = -1;
        JNIEnv *env = nullptr;
        if (engine && vm && vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) == JNI_OK)
            env->DeleteGlobalRef(engine);
        engine = nullptr;
    }

public:
    ~AndroidRanker() {
        {
            std::lock_guard lock(mutex);
            stop = true;
        }
        wake.notify_one();
        if (worker.joinable()) worker.join();
        detach();
    }

    bool valid(uint64_t expected) {
        std::lock_guard lock(mutex);
        return generation == expected;
    }

    bool open(JNIEnv *env, Publish callback) {
        if (gettid() != getpid()) return false;
        if (worker.joinable()) return true;
        if (env->GetJavaVM(&vm) != JNI_OK) return false;
        struct Guard {
            AndroidRanker *self;
            ~Guard() { if (!self->worker.joinable()) self->detach(); }
        } guard{this};
        looper = ALooper_forThread();
        if (!looper) return false;
        ALooper_acquire(looper);
        auto cls = env->FindClass("com/voltline/vime/engine/NativeEngine");
        if (!cls) return false;
        engine = static_cast<jclass>(env->NewGlobalRef(cls));
        env->DeleteLocalRef(cls);
        if (!engine) return false;
        update = env->GetStaticMethodID(engine, "onUpdate", "(Ljava/lang/String;)V");
        if (!update) return false;
        signal = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
        if (signal < 0) return false;
        publish = callback;
        if (ALooper_addFd(looper, signal, ALOOPER_POLL_CALLBACK, ALOOPER_EVENT_INPUT,
            [](int, int, void *self) {
                try { return static_cast<AndroidRanker *>(self)->deliver(); }
                catch (...) { return 1; }
            }, this) != 1) return false;
        worker = std::thread([this] { run(); });
        return true;
    }

    void enqueue(RankInput input, const std::string &root, std::string context) {
        std::lock_guard lock(mutex);
        ++generation;
        ready.reset();
        next = Work{std::move(input), root, std::move(context), generation};
        wake.notify_one();
    }

    void invalidate(bool unload) {
        std::lock_guard lock(mutex);
        ++generation;
        ready.reset();
        next.reset();
        clear = true;
        release |= unload;
        wake.notify_one();
    }
};
} // namespace vime
