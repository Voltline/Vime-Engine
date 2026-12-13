#include "management.hpp"
#include <iostream>
#include <cstdlib>

#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)
using namespace vime;

int main(int argc, char **argv) {
    CHECK(argc == 2);
    vime_dictionary *dict = nullptr;
    CHECK(vime_dictionary_map(argv[1], &dict) == VIME_OK);
    Personal store("");
    CHECK(store.edit([](PersonalWords &rows) {
        rows[{VIME_ZH, "nihao", "ni hao", "你好", VIME_REGISTERED}] = {1, 0};
        rows[{VIME_ZH, "nh", "ni hao", "你好", VIME_REGISTERED}] = {1, 0};
        rows[{VIME_JA, "かな", "カナ", "仮名", VIME_LEARNED}] = {2, 0};
        rows[{VIME_KOREAN, "한국", "ㅎㅏㄴㄱㅜㄱ", "한국", VIME_LEARNED}] = {4, 0};
        return VIME_OK;
    }) == VIME_OK);
    auto run = [&](std::string op, std::string lang, std::string data = {}) {
        return LearnedRequest{op, lang, "", "", data}.run(store, dict);
    };
    auto incoming = base64("你好\tNI’hao\t22\n错\t123\t3\n");
    CHECK(run("import", "zh", incoming) == "{\"added\":1,\"skipped\":1}");
    CHECK(run("import", "zh", incoming) == "{\"added\":0,\"skipped\":2}");
    CHECK(run("list", "zh").find("\"count\":22") != std::string::npos);
    CHECK(run("export", "ja").find(base64("仮名\tかな\t2\n")) != std::string::npos);
    CHECK(run("export", "ko").find(base64("한국\t4\n")) != std::string::npos);
    CHECK(run("summary", "all").starts_with("{\"dictionary\":1,\"learned\":3,"));
    CHECK(run("clear", "ja") == "{\"ok\":true}");
    CHECK(run("list", "ja") == "{\"entries\":[]}");
    CHECK(run("list", "ko").find("한국") != std::string::npos);
    CHECK(run("clear", "all") == "{\"ok\":true}");
    CHECK(store.words().size() == 2);
    CHECK(store.edit([](PersonalWords &rows) {
        rows.clear();
        return VIME_STALE;
    }) == VIME_STALE);
    CHECK(store.words().size() == 2);
    for (auto raw : {"a", "ab", "abc", "你好", "رمز"}) CHECK(unbase64(base64(raw), 12) == raw);
    vime_dictionary_close(dict);
}
