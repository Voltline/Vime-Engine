#include <jni.h>
#include <vime/host.h>
#include "dictionary.hpp"
#include "english.hpp"
#include "android_json.hpp"
#include "calculation.hpp"
#include "interchange.hpp"
#include <mutex>

namespace {
using Host = std::unique_ptr<vime_host, decltype(&vime_host_close)>;
Host current{nullptr, vime_host_close};
std::mutex owner;
// The Android controller announces the next field's privacy before startInput.
// Consume that announcement once, never carry it across actual key events.
bool pending_learning = false;
std::string cache_directory;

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
    if (!json) return env->NewStringUTF("{}");
    std::string_view data(json);
    const auto newline = data.find('\n');
    if (!vime::decode(data.substr(0, newline), decoded)) return env->NewStringUTF("{}");
    if (newline != data.npos) {
        std::u32string tail;
        if (!vime::decode(data.substr(newline + 1), tail)) return env->NewStringUTF("{}");
        decoded += U'\n';
        decoded += tail;
    }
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

void read_archive(JNIEnv *env, vime::Registry &target, std::string data) {
    if (data.size() > 1024 * 1024) throw VIME_OUT_OF_RANGE;
    // JSON control characters are only legal as whitespace outside strings.
    for (auto &ch : data) if (ch == '\r' || ch == '\n' || ch == '\t') ch = ' ';
    auto raw = result(env, data.c_str());
    if (!raw) throw VIME_INVALID_INPUT;
    vime::AndroidJSON(env, raw, 1024 * 1024).registrations(target, text);
    env->DeleteLocalRef(raw);
}

std::string dictionary_request(JNIEnv *env, vime_host *host, jstring argument) {
    auto site = vime::management(host);
    vime::AndroidJSON json(env, argument, 3 * 1024 * 1024);
    auto operation = text(env, json.string("op"));
    auto language = text(env, json.string("lang"));
    if (language != "zh" && language != "ja") throw VIME_INVALID_INPUT;
    vime::Registry rows{site.dictionary, language == "ja"};
    vime::Personal store(site.path);
    if (operation == "list" || operation == "export") {
        if (store.open() != VIME_OK) throw VIME_IO_ERROR;
        rows.collect(store.words());
        if (operation == "list") return rows.serialize();
        auto format = json.optional_string(json.root, "format", text).value_or("json");
        if (format != "json" && format != (rows.japanese ? "mozc" : "text")) throw VIME_INVALID_INPUT;
        vime::ExchangeFile file(cache_directory, text(env, json.string("path")), "vime_dict_export_");
        file.write(rows.serialize(format == "json"));
        return "{\"ok\":true}";
    }
    if (operation == "importScel" && !rows.japanese) {
        vime::ExchangeFile file(cache_directory, text(env, json.string("path")), "vime_scel_import_");
        auto bytes = file.read(32 * 1024 * 1024);
        auto reply = vime::CellDictionary{bytes}.merge(store, site.dictionary);
        vime::reload_management(host);
        return reply;
    }
    if (operation == "save") read_archive(env, rows, text(env, json.string("archive")));
    else if (operation == "import") {
        vime::ExchangeFile file(cache_directory, text(env, json.string("path")), "vime_dict_import_");
        auto doc = vime::decode_document(file.read(4 * 1024 * 1024));
        auto pos = doc.find_first_not_of(" \n\r\t");
        if (pos != doc.npos && doc[pos] == '{') read_archive(env, rows, std::move(doc));
        else rows.parse_lines(doc);
    } else throw VIME_INVALID_INPUT;
    unsigned added = 0;
    auto status = store.edit([&](vime::PersonalWords &words) {
        added = rows.apply(words, operation == "import");
        return VIME_OK;
    });
    if (status != VIME_OK) throw status;
    vime::reload_management(host);
    return "{\"ok\":true,\"added\":" + std::to_string(added) +
        ",\"skipped\":" + std::to_string(rows.skipped + rows.entries.size() - added) + "}";
}

jstring request(JNIEnv *env, const char *command, jint value = 0, jint extra = 0,
                jstring argument = nullptr, jstring name = nullptr) {
    try {
        auto key = name ? text(env, name) : std::string(command);
        std::lock_guard lock(owner);
        auto *host = current.get();
        if (key == "dictionary") {
            try { return result(env, dictionary_request(env, host, argument).c_str()); }
            catch (...) { return env->ExceptionCheck() ? nullptr : env->NewStringUTF("{\"error\":\"dictionary\"}"); }
        }
        if (key == "learned") {
            try {
                vime::AndroidJSON json(env, argument, 6 * 1024 * 1024);
                vime::LearnedRequest req;
                req.operation = text(env, json.string("op"));
                req.language = text(env, json.string("lang"));
                if (req.operation == "forget") {
                    req.text = text(env, json.string("text"));
                    req.reading = text(env, json.string("reading"));
                }
                if (req.operation == "import") req.data = text(env, json.string("data"));
                return result(env, vime::learned_words(host, req).c_str());
            } catch (...) {
                return env->ExceptionCheck() ? nullptr : env->NewStringUTF("{\"error\":\"learningStore\"}");
            }
        }
        if (key == "startInput") {
            auto allow = pending_learning;
            pending_learning = false;
            auto frame = vime_host_send(host, "startInput", 0, 0, "", 0);
            if (allow && frame) frame = vime_host_send(host, "privateInput", 0, 0, "", 0);
            return result(env, frame);
        }
        if (key != "setPreferences" && key != "keyInfo" && key != "setMode" && key != "state")
            pending_learning = false;
        if (key == "privateInput") pending_learning = value == 0;
        if (key == "resolveLetterTap" || key == "letterTapDone")
            return result(env, vime::AndroidJSON(env, argument).tap(host, text, key == "letterTapDone").c_str());
        if (key == "catalogs") return result(env, vime::catalogs(host).c_str());
        if (key == "keyInfo") return result(env, vime::AndroidJSON(env, argument).keys(host, text).c_str());
        if (key == "setPreferences") {
            const int bits = vime::AndroidJSON(env, argument).preferences(text);
            return result(env, vime_host_send(host, "configure", bits, 0, "", 0));
        }
        if (key == "glide") return result(env, vime::AndroidJSON(env, argument).glide(host).c_str());
        if (key == "selectionReading") {
            auto selected = text(env, vime::AndroidJSON(env, argument).string("text"));
            auto frame = vime_host_send(host, "selectionReading", value, 0, selected.c_str(), 0);
            // The caller only replaces a selection when the response is not {}.
            if (!frame || !std::string_view(frame).starts_with("{\"status\":0,")) return env->NewStringUTF("{}");
            return result(env, frame);
        }
        if (key == "observeDocument") {
            auto before = text(env, vime::AndroidJSON(env, argument).string("before"));
            return result(env, vime_host_send(host, "setLeftContext", 0, 0, before.c_str(), 0));
        }
        auto input = text(env, argument);
        if (key == "calculation") return result(env, ("{" + vime::calculation::fields(input) + "}").c_str());
        if (key == "hanReading" || key == "kanaReading")
            return result(env, vime::lookup_reading(host, key == "kanaReading", input).c_str());
        if (key == "contraction") return result(env, vime::contraction(input).c_str());
        return result(env, vime_host_send(host, key.c_str(), value, extra, input.c_str(), 0));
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
        auto cache_path = text(env, cache);
        Host host(vime_host_open_with_store((directory + "/native.vdict").c_str(), cache_path.c_str(),
                                             store.empty() ? nullptr : store.c_str()), vime_host_close);
        if (!host) return JNI_FALSE;
        std::lock_guard lock(owner);
        pending_learning = false;
        cache_directory.swap(cache_path);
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
