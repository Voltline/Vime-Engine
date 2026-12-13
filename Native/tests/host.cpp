#include <vime/host.h>
#include <cstdlib>
#include <iostream>
#include <memory>
#include <string>
#include <string_view>

#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)

static uint64_t revision(const std::string &json) {
    constexpr std::string_view token = "\"revision\":";
    auto at = json.find(token);
    CHECK(at != json.npos);
    return std::stoull(json.substr(at + token.size()));
}

int main(int argc, char **argv) {
    CHECK(argc == 2);
    std::unique_ptr<vime_host, decltype(&vime_host_close)> host(vime_host_open(argv[1]), vime_host_close);
    CHECK(host);
    auto send = [&](const char *action, const char *arg = "", int value = 0, int extra = 0,
                    uint64_t token = 0, int status = 0) {
        auto raw = vime_host_send(host.get(), action, value, extra, arg, token);
        CHECK(raw);
        std::string json = raw;
        CHECK(json.starts_with("{\"status\":" + std::to_string(status) + ","));
        if (status) CHECK(json.find("\"edits\":[]") != json.npos);
        return json;
    };
    auto contains = [](const std::string &s, std::string_view text) { return s.find(text) != s.npos; };
    CHECK(contains(send("type", "nihaoshijie"), "\"caret\":11"));
    auto initial = revision(send("state"));
    send("moveCaret", "", 5);
    send("select", "", 0, 0, initial, 5);
    send("backspace");
    auto corrected = send("type", "i");
    CHECK(contains(corrected, "\"text\":\"你还\""));
    CHECK(contains(send("select", "", 0, 0, revision(corrected)), "\"preedit\":\"你还shijie\""));
    CHECK(contains(send("setCaret"), "\"caret\":2"));
    CHECK(contains(send("type", "a"), "\"preedit\":\"你还ashijie\""));
    send("startInput");
    auto ni = revision(send("type", "ni"));
    CHECK(contains(send("select", "", 0, 0, ni), "\"insert\":\"你\""));
    send("restore", "尼", 0, 0, ni, 5);
    CHECK(contains(send("restore", "你", 0, 0, ni), "\"delete\":1"));
    CHECK(contains(send("state"), "\"preedit\":\"ni\""));
    auto stale = revision(send("state"));
    send("privateInput", "", 0);
    send("type", "ni");
    send("select", "", 0, 0, stale, 5);
    CHECK(contains(send("setMode", "", 1), "\"insert\":\"你\""));
    CHECK(contains(send("kana", "", 1), "\"preedit\":\"か\""));
    CHECK(contains(send("kanaModifier"), "\"preedit\":\"が\""));
    send("clearComposition");
    send("type", "kana");
    send("space");
    CHECK(contains(send("enter"), "\"insert\":\"仮名\""));
    send("setMode", "", 2);
    send("type", "ㅎㅏㄴㄱㅡㄹ");
    CHECK(contains(send("backspace"), "\"preedit\":\"한그\""));
    CHECK(contains(send("toggleEnglish"), "\"insert\":\"한그\""));
    auto typed = send("type", "hel");
    CHECK(contains(typed, "\"insert\":\"hel\""));
    CHECK(contains(typed, "\"text\":\"hello\""));
    send("setLeftContext", "elsewhere");
    send("select", "", 0, 0, revision(typed), 5);
    CHECK(contains(send("insertLiteral", "𠮷\"\\\n"), "\"insert\":\"𠮷\\\"\\\\\\u000a\""));
    for (int i = 0; i < 128; ++i) {
        send("startInput");
        send("setMode", "", 0);
        auto before = revision(send("type", "ni"));
        CHECK(revision(send("handleMemoryPressure")) == before);
        send("startInput");
        send("select", "", 0, 0, before, 5);
        CHECK(contains(send("state"), "\"edits\":[]"));
    }
}
