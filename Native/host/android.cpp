#include <jni.h>
#include <vime/host.h>
#include "dictionary.hpp"
#include "english.hpp"
#include <mutex>

namespace {
using Host = std::unique_ptr<vime_host, decltype(&vime_host_close)>;
Host current{nullptr, vime_host_close};
std::mutex owner;

// JNI modified UTF-8 encodes surrogate halves independently. Convert from
// the UTF-16 API instead, including supplementary emoji and CJK characters.
std::string text(JNIEnv *env, jstring value) {
    if (!value) return {};
    auto length = env->GetStringLength(value);
    std::vector<jchar> chars(length);
    if (length) env->GetStringRegion(value, 0, length, chars.data());
    if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
    std::u32string scalars;
    for (size_t i = 0; i < chars.size(); ++i) {
        char32_t c = chars[i];
        if (c >= 0xd800 && c <= 0xdbff) {
            if (++i == chars.size() || chars[i] < 0xdc00 || chars[i] > 0xdfff) throw VIME_INVALID_INPUT;
            c = 0x10000 + ((c - 0xd800) << 10) + chars[i] - 0xdc00;
        } else if (!c || (c >= 0xdc00 && c <= 0xdfff)) throw VIME_INVALID_INPUT;
        scalars.push_back(c);
    }
    return vime::encode(scalars);
}

jstring result(JNIEnv *env, const char *json) {
    std::u32string decoded;
    if (!json || !vime::decode(json, decoded)) return env->NewStringUTF("{}");
    std::vector<jchar> units;
    for (auto code : decoded) {
        if (code > 0xffff) {
            code -= 0x10000;
            units.push_back(jchar(0xd800 + (code >> 10)));
            code = 0xdc00 + (code & 1023);
        }
        units.push_back(jchar(code));
    }
    return env->NewString(units.data(), jsize(units.size()));
}

jstring request(JNIEnv *env, const char *command, jint value = 0, jint extra = 0,
                jstring argument = nullptr, jstring name = nullptr) {
    try {
        auto key = name ? text(env, name) : std::string(command);
        auto input = text(env, argument);
        // The Android space-key handler expects plain text, including an empty result.
        if (key == "contraction") return result(env, vime::contraction(input).c_str());
        std::lock_guard lock(owner);
        return result(env, vime_host_send(current.get(), key.c_str(), value, extra, input.c_str(), 0));
    } catch (...) { return env->ExceptionCheck() ? nullptr : env->NewStringUTF("{}"); }
}
}

#define ENGINE(name) Java_com_voltline_vime_engine_NativeEngine_##name
extern "C" {
JNIEXPORT jboolean JNICALL ENGINE(start)(JNIEnv *env, jclass, jstring data, jstring resources, jstring cache) {
    try {
        auto directory = text(env, resources);
        if (directory.empty()) return JNI_FALSE;
        auto root = text(env, data);
        auto store = root.empty() ? std::string{} : root + "/native.vusr";
        Host host(vime_host_open_with_store((directory + "/native.vdict").c_str(), text(env, cache).c_str(),
                                             store.empty() ? nullptr : store.c_str()), vime_host_close);
        if (!host) return JNI_FALSE;
        std::lock_guard lock(owner);
        current.swap(host);
        return JNI_TRUE;
    } catch (...) { return JNI_FALSE; }
}
JNIEXPORT jstring JNICALL ENGINE(call)(JNIEnv *env, jclass, jstring key, jint value, jstring input) {
    return request(env, "", value, 0, input, key);
}
JNIEXPORT void JNICALL ENGINE(setLeftContext)(JNIEnv *env, jclass, jstring left) {
    request(env, "setLeftContext", 0, 0, left);
}
#define SIMPLE(name) JNIEXPORT jstring JNICALL ENGINE(name)(JNIEnv *env, jclass) { return request(env, #name); }
#define TEXT(name) JNIEXPORT jstring JNICALL ENGINE(name)(JNIEnv *env, jclass, jstring input) { return request(env, #name, 0, 0, input); }
#define NUMBER(name) JNIEXPORT jstring JNICALL ENGINE(name)(JNIEnv *env, jclass, jint i) { return request(env, #name, i); }
#define PAIR(name) JNIEXPORT jstring JNICALL ENGINE(name)(JNIEnv *env, jclass, jint i, jint j) { return request(env, #name, i, j); }
SIMPLE(startInput)
SIMPLE(backspace)
SIMPLE(space)
SIMPLE(enter)
SIMPLE(confirm)
SIMPLE(kanaModifier)
TEXT(hostChanged)
TEXT(type)
TEXT(insertLiteral)
TEXT(chooseSyllable)
NUMBER(select)
NUMBER(kanaPunctuation)
PAIR(setMode)
PAIR(kana)
}
