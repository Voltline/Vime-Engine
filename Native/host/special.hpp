#pragma once
#include <algorithm>
#include <cstdio>
#include <ctime>
#include <string>
#include <string_view>
#include <vector>

namespace vime::special {
struct Options {
    std::string date_format = "chinese"; // chinese | hyphen | slash
    std::string time_format = "colon";   // colon | chinese
    bool traditional = false;
    bool has_offset = false;
    int offset_seconds = 0;
    uint32_t fixed_date = 0; // YYYYMMDD when set explicitly by host
};

struct LocalClock {
    int year = 1970, month = 1, day = 1, hour = 0, minute = 0, wday = 0;
};

inline int month_days(int year, int month) {
    static constexpr int days[] = {0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    const bool leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    return days[month] + (month == 2 && leap);
}

inline LocalClock add_days(LocalClock c, int delta) {
    while (delta > 0) {
        if (++c.day > month_days(c.year, c.month)) {
            c.day = 1;
            if (++c.month > 12) { ++c.year; c.month = 1; }
        }
        c.wday = (c.wday + 1) % 7;
        --delta;
    }
    while (delta < 0) {
        if (--c.day < 1) {
            if (--c.month < 1) { --c.year; c.month = 12; }
            c.day = month_days(c.year, c.month);
        }
        c.wday = (c.wday + 6) % 7;
        ++delta;
    }
    return c;
}

inline int day_of_week(int y, int m, int d) {
    // Sakamoto's algorithm: 0 = Sunday .. 6 = Saturday.
    static constexpr int t[] = {0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4};
    if (m < 3) --y;
    return (y + y / 4 - y / 100 + y / 400 + t[m - 1] + d) % 7;
}

inline LocalClock current_clock(const Options &opt) {
    std::time_t now = std::time(nullptr);
    std::tm tm{};
    if (opt.has_offset) {
        now += opt.offset_seconds;
        gmtime_r(&now, &tm);
    } else {
        localtime_r(&now, &tm);
    }
    LocalClock c{tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_wday};
    if (opt.fixed_date >= 10101 && opt.fixed_date <= 99991231) {
        c.year = int(opt.fixed_date / 10000);
        c.month = int(opt.fixed_date / 100 % 100);
        c.day = int(opt.fixed_date % 100);
        c.wday = day_of_week(c.year, c.month, c.day);
    }
    return c;
}

inline uint32_t today_yyyymmdd(const Options &opt) {
    auto c = current_clock(opt);
    return uint32_t(c.year * 10000 + c.month * 100 + c.day);
}

inline std::vector<std::string> chinese_candidates(std::string_view raw, const Options &opt) {
    std::string key;
    key.reserve(raw.size());
    for (char ch : raw) {
        if (ch == '\'') continue;
        if (ch < 'a' || ch > 'z') return {};
        key += ch;
    }
    if (key.empty()) return {};

    const auto now = current_clock(opt);
    static constexpr struct { std::string_view code; int delta; } day_triggers[] = {
        {"rq", 0}, {"riqi", 0}, {"jt", 0}, {"jintian", 0},
        {"mt", 1}, {"mingtian", 1}, {"ht", 2}, {"houtian", 2},
        {"zt", -1}, {"zuotian", -1}, {"qt", -2}, {"qiantian", -2}
    };
    for (const auto &trigger : day_triggers) {
        if (key != trigger.code) continue;
        auto d = add_days(now, trigger.delta);
        char buf[32];
        if (opt.date_format == "hyphen")
            std::snprintf(buf, sizeof(buf), "%04d-%02d-%02d", d.year, d.month, d.day);
        else if (opt.date_format == "slash")
            std::snprintf(buf, sizeof(buf), "%04d/%02d/%02d", d.year, d.month, d.day);
        else
            std::snprintf(buf, sizeof(buf), "%d年%d月%d日", d.year, d.month, d.day);
        return {buf};
    }

    if (key == "sj" || key == "shijian" || key == "xz" || key == "xianzai") {
        char buf[32];
        if (opt.time_format == "chinese")
            std::snprintf(buf, sizeof(buf), opt.traditional ? "%d時%02d分" : "%d时%02d分", now.hour, now.minute);
        else
            std::snprintf(buf, sizeof(buf), "%02d:%02d", now.hour, now.minute);
        return {buf};
    }

    static constexpr std::string_view weekdays[] = {"日", "一", "二", "三", "四", "五", "六"};
    const auto w = weekdays[size_t(now.wday % 7)];
    if (key == "xq" || key == "xingqi") return {std::string("星期") + std::string(w)};
    if (key == "zj" || key == "zhouji") return {std::string(opt.traditional ? "週" : "周") + std::string(w)};
    return {};
}
} // namespace vime::special
