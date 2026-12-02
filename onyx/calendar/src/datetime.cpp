// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "datetime.h"

#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <mutex>
#include <stdexcept>
#include <unordered_set>
#include <unicode/ucal.h>
#include <unicode/ustring.h>

namespace chrono = std::chrono;

static constexpr int64_t SecondsPerDay = 86400;

static int64_t floorDiv(int64_t value, int64_t divisor)
{
    return value / divisor - (value % divisor < 0 ? 1 : 0);
}

static chrono::year_month_day ymdOf(int64_t days)
{
    return chrono::year_month_day(chrono::sys_days(chrono::sys_days::duration(days)));
}

static bool parseDigits(std::string_view text, size_t from, size_t count, int* value)
{
    int result = 0;
    for (size_t i = from; i < from + count; ++i) {
        if (text[i] < '0' || text[i] > '9')
            return false;
        result = result * 10 + (text[i] - '0');
    }
    *value = result;
    return true;
}

Date::Date(int y, int m, int d)
{
    const chrono::year_month_day ymd{chrono::year(y), chrono::month(unsigned(m)), chrono::day(unsigned(d))};
    if (y != 0 && m >= 1 && d >= 1 && ymd.ok())
        m_days = chrono::sys_days(ymd).time_since_epoch().count();
}

Date Date::fromDays(int64_t daysSinceEpoch)
{
    Date date;
    date.m_days = daysSinceEpoch;
    return date;
}

Date Date::fromIsoString(std::string_view text)
{
    int y = 0;
    int m = 0;
    int d = 0;
    if (text.size() != 10 || text[4] != '-' || text[7] != '-' || !parseDigits(text, 0, 4, &y)
            || !parseDigits(text, 5, 2, &m) || !parseDigits(text, 8, 2, &d))
        return {};
    return Date(y, m, d);
}

Date Date::fromCompactString(std::string_view text)
{
    int y = 0;
    int m = 0;
    int d = 0;
    if (text.size() != 8 || !parseDigits(text, 0, 4, &y) || !parseDigits(text, 4, 2, &m)
            || !parseDigits(text, 6, 2, &d))
        return {};
    return Date(y, m, d);
}

Date Date::currentDate()
{
    return DateTime::currentDateTime().date();
}

int Date::year() const
{
    return isValid() ? int(ymdOf(m_days).year()) : 0;
}

int Date::month() const
{
    return isValid() ? int(unsigned(ymdOf(m_days).month())) : 0;
}

int Date::day() const
{
    return isValid() ? int(unsigned(ymdOf(m_days).day())) : 0;
}

int Date::dayOfWeek() const
{
    if (!isValid())
        return 0;
    return int(chrono::weekday(chrono::sys_days(chrono::sys_days::duration(m_days))).iso_encoding());
}

int Date::daysInMonth() const
{
    if (!isValid())
        return 0;
    const chrono::year_month_day ymd = ymdOf(m_days);
    return int(unsigned(chrono::year_month_day_last(ymd.year(), chrono::month_day_last(ymd.month())).day()));
}

int Date::weekNumber() const
{
    if (!isValid())
        return 0;
    // The week belongs to the year of its Thursday.
    const Date thursday = addDays(4 - dayOfWeek());
    return int(Date(thursday.year(), 1, 1).daysTo(thursday) / 7 + 1);
}

Date Date::addDays(int64_t days) const
{
    return isValid() ? fromDays(m_days + days) : Date();
}

Date Date::addMonths(int months) const
{
    if (!isValid())
        return {};
    const chrono::year_month_day ymd = ymdOf(m_days);
    const int index = int(ymd.year()) * 12 + int(unsigned(ymd.month())) - 1 + months;
    const int y = int(floorDiv(index, 12));
    const int m = index - y * 12 + 1;
    const int last = Date(y, m, 1).daysInMonth();
    return Date(y, m, std::min(int(unsigned(ymd.day())), last));
}

Date Date::addYears(int years) const
{
    return addMonths(years * 12);
}

std::string Date::toIsoString() const
{
    if (!isValid())
        return {};
    char buffer[16];
    std::snprintf(buffer, sizeof(buffer), "%04d-%02d-%02d", year(), month(), day());
    return buffer;
}

std::string Date::toCompactString() const
{
    if (!isValid())
        return {};
    char buffer[16];
    std::snprintf(buffer, sizeof(buffer), "%04d%02d%02d", year(), month(), day());
    return buffer;
}

Time::Time(int hour, int minute, int second)
{
    if (hour >= 0 && hour < 24 && minute >= 0 && minute < 60 && second >= 0 && second < 60)
        m_seconds = hour * 3600 + minute * 60 + second;
}

Time Time::fromSecondsSinceMidnight(int seconds)
{
    Time time;
    if (seconds >= 0 && seconds < SecondsPerDay)
        time.m_seconds = seconds;
    return time;
}

TimeZone TimeZone::utc()
{
    TimeZone zone;
    zone.m_kind = Kind::Utc;
    return zone;
}

TimeZone TimeZone::fixed(int offsetSeconds)
{
    TimeZone zone;
    zone.m_kind = Kind::Fixed;
    zone.m_offset = offsetSeconds;
    return zone;
}

static const char* internZoneId(std::string_view id)
{
    static std::mutex mutex;
    static std::unordered_set<std::string> zones;
    std::lock_guard<std::mutex> lock(mutex);
    auto [it, inserted] = zones.emplace(id);
    return it->c_str();
}

static bool resolveCanonicalZone(std::string_view id, std::string* out)
{
    if (id.empty())
        return false;
    UErrorCode status = U_ZERO_ERROR;
    UChar input[128];
    int32_t inputLen = 0;
    u_strFromUTF8(input, 128, &inputLen, id.data(), int32_t(id.size()), &status);
    if (U_FAILURE(status) || inputLen <= 0)
        return false;
    UChar canonical[128];
    const int32_t canonicalLen = ucal_getCanonicalTimeZoneID(input, inputLen, canonical, 128, nullptr, &status);
    if (U_FAILURE(status) || canonicalLen <= 0)
        return false;
    char utf8[256];
    int32_t utf8Len = 0;
    u_strToUTF8(utf8, sizeof(utf8), &utf8Len, canonical, canonicalLen, &status);
    if (U_FAILURE(status) || utf8Len <= 0)
        return false;
    const std::string_view result(utf8, size_t(utf8Len));
    if (result == "Etc/Unknown")
        return false;
    if (out)
        *out = std::string(result);
    return true;
}

static int icuZoneOffsetAt(const char* zoneId, int64_t secondsSinceEpoch)
{
    if (!zoneId || !*zoneId)
        return 0;
    UErrorCode status = U_ZERO_ERROR;
    UChar utf16[128];
    int32_t utf16Len = 0;
    u_strFromUTF8(utf16, 128, &utf16Len, zoneId, -1, &status);
    if (U_FAILURE(status) || utf16Len <= 0)
        return 0;
    UCalendar* cal = ucal_open(utf16, utf16Len, nullptr, UCAL_DEFAULT, &status);
    if (U_FAILURE(status) || !cal) {
        if (cal)
            ucal_close(cal);
        return 0;
    }
    ucal_setMillis(cal, double(secondsSinceEpoch) * 1000.0, &status);
    const int32_t zoneOffsetMs = ucal_get(cal, UCAL_ZONE_OFFSET, &status);
    const int32_t dstOffsetMs = ucal_get(cal, UCAL_DST_OFFSET, &status);
    ucal_close(cal);
    return U_SUCCESS(status) ? int((zoneOffsetMs + dstOffsetMs) / 1000) : 0;
}

TimeZone TimeZone::fromId(std::string_view id)
{
    TimeZone zone;
    zone.m_kind = Kind::Invalid;
    std::string canonical;
    if (!resolveCanonicalZone(id, &canonical))
        return zone;
    zone.m_zoneId = internZoneId(canonical);
    zone.m_kind = Kind::Named;
    return zone;
}

const char* TimeZone::zoneId() const
{
    if (m_kind == Kind::Named)
        return m_zoneId;
    if (m_kind != Kind::Local)
        return nullptr;
    if (const char* tz = std::getenv("TZ"); tz && *tz) {
        std::string canonical;
        if (resolveCanonicalZone(tz, &canonical))
            return internZoneId(canonical);
    }
    std::ifstream file("/etc/timezone");
    std::string line;
    if (std::getline(file, line)) {
        while (!line.empty() && (line.back() == '\r' || line.back() == ' ' || line.back() == '\t'))
            line.pop_back();
        std::string canonical;
        if (resolveCanonicalZone(line, &canonical))
            return internZoneId(canonical);
    }
    return internZoneId("UTC");
}

std::string TimeZone::id() const
{
    const char* named = zoneId();
    if (named)
        return std::string(named);
    return m_kind == Kind::Utc ? "UTC" : std::string();
}

int TimeZone::offsetAt(int64_t secondsSinceEpoch) const
{
    if (m_kind == Kind::Fixed)
        return m_offset;
    const char* named = zoneId();
    if (!named)
        return 0;
    return icuZoneOffsetAt(named, secondsSinceEpoch);
}

int64_t TimeZone::toEpoch(int64_t localSeconds) const
{
    if (m_kind == Kind::Fixed)
        return localSeconds - m_offset;
    const char* named = zoneId();
    if (!named)
        return localSeconds;
    const int offset0 = icuZoneOffsetAt(named, localSeconds);
    const int64_t guess = localSeconds - offset0;
    const int offset1 = icuZoneOffsetAt(named, guess);
    if (offset1 == offset0)
        return guess;
    const int64_t candidate = localSeconds - offset1;
    // In a gap or fold, prefer the offset in effect just before the transition.
    return icuZoneOffsetAt(named, candidate - 1) == offset1 ? candidate : guess;
}

DateTime::DateTime(Date date, Time time, TimeZone zone)
    : m_zone(zone)
{
    if (!date.isValid() || !zone.isValid())
        return;
    const int64_t local = date.daysSinceEpoch() * SecondsPerDay + (time.isValid() ? time.secondsSinceMidnight() : 0);
    m_seconds = zone.toEpoch(local);
    m_valid = true;
}

DateTime DateTime::fromSecsSinceEpoch(int64_t secs, TimeZone zone)
{
    DateTime dateTime;
    dateTime.m_seconds = secs;
    dateTime.m_zone = zone;
    dateTime.m_valid = zone.isValid();
    return dateTime;
}

DateTime DateTime::currentDateTime()
{
    return fromSecsSinceEpoch(chrono::floor<chrono::seconds>(chrono::system_clock::now()).time_since_epoch().count());
}

int64_t DateTime::localSeconds() const
{
    return m_seconds + m_zone.offsetAt(m_seconds);
}

Date DateTime::date() const
{
    return m_valid ? Date::fromDays(floorDiv(localSeconds(), SecondsPerDay)) : Date();
}

Time DateTime::time() const
{
    if (!m_valid)
        return {};
    const int64_t local = localSeconds();
    return Time::fromSecondsSinceMidnight(int(local - floorDiv(local, SecondsPerDay) * SecondsPerDay));
}

DateTime DateTime::toTimeZone(TimeZone zone) const
{
    if (!m_valid)
        return {};
    return fromSecsSinceEpoch(m_seconds, zone);
}

DateTime DateTime::addSecs(int64_t secs) const
{
    if (!m_valid)
        return {};
    return fromSecsSinceEpoch(m_seconds + secs, m_zone);
}

DateTime DateTime::addDays(int64_t days) const
{
    if (!m_valid)
        return {};
    return DateTime(date().addDays(days), time(), m_zone);
}

bool DateTime::operator==(const DateTime& other) const
{
    if (!m_valid || !other.m_valid)
        return m_valid == other.m_valid;
    return m_seconds == other.m_seconds;
}

std::strong_ordering DateTime::operator<=>(const DateTime& other) const
{
    if (!m_valid || !other.m_valid)
        return m_valid <=> other.m_valid;
    return m_seconds <=> other.m_seconds;
}
