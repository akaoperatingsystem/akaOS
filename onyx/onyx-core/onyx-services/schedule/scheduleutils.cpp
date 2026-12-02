// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "scheduleutils.h"

#include "base/file.h"
#include "base/strings.h"

#include <cmath>
#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <mutex>
#include <unordered_map>

using namespace std::chrono;

namespace ScheduleUtils {

static constexpr double kPi = 3.14159265358979323846;

static double radians(double degrees)
{
    return degrees * kPi / 180.0;
}

// One ISO 6709 angle of zone.tab: a sign, the degrees in `degreeDigits`
// digits, then minutes and optionally seconds.
static std::optional<double> parseAngle(std::string_view text, size_t degreeDigits)
{
    if (text.empty() || (text[0] != '+' && text[0] != '-'))
        return std::nullopt;
    const std::string_view digits = text.substr(1);
    if (digits.size() != degreeDigits + 2 && digits.size() != degreeDigits + 4)
        return std::nullopt;
    const auto degrees = onyx::base::strings::toNumber<int>(digits.substr(0, degreeDigits));
    const auto minutes = onyx::base::strings::toNumber<int>(digits.substr(degreeDigits, 2));
    const auto seconds = digits.size() > degreeDigits + 2
            ? onyx::base::strings::toNumber<int>(digits.substr(degreeDigits + 2))
            : std::optional<int>(0);
    if (!degrees || !minutes || !seconds)
        return std::nullopt;
    const double value = *degrees + *minutes / 60.0 + *seconds / 3600.0;
    return text[0] == '-' ? -value : value;
}

static std::mutex &tzMutex()
{
    static std::mutex mutex;
    return mutex;
}

static Zone internZone(const std::string &id)
{
    std::lock_guard<std::mutex> lock(tzMutex());
    static std::unordered_map<std::string, TimeZone> zones;
    auto [it, inserted] = zones.emplace(id, TimeZone {id});
    return &it->second;
}

static bool hasZoneData(const std::string &id)
{
    if (id == "UTC" || id == "Etc/UTC" || id == "GMT")
        return true;
    std::error_code ec;
    return std::filesystem::is_regular_file("/usr/share/zoneinfo/" + id, ec);
}

template<typename Fn>
static auto withTz(const std::string &tz, Fn &&fn)
{
    std::lock_guard<std::mutex> lock(tzMutex());
    const char *prev = std::getenv("TZ");
    std::string saved = prev ? prev : std::string();
    const bool hadPrev = prev != nullptr;
    if (tz.empty() || tz == "UTC")
        setenv("TZ", "UTC0", 1);
    else
        setenv("TZ", tz.c_str(), 1);
    tzset();
    auto result = fn();
    if (hadPrev)
        setenv("TZ", saved.c_str(), 1);
    else
        unsetenv("TZ");
    tzset();
    return result;
}

static sys_time<Milliseconds> localToSys(Date date, Milliseconds timeOfDay, Zone z, bool later)
{
    const std::string id = z ? z->id : "UTC";
    const auto wholeSecs = floor<seconds>(timeOfDay);
    const Milliseconds sub = timeOfDay - wholeSecs;
    if (id == "UTC" || id == "Etc/UTC" || id == "GMT")
        return sys_days(date) + timeOfDay;

    return withTz(id, [&] {
        std::tm tm {};
        tm.tm_year = int(date.year()) - 1900;
        tm.tm_mon = unsigned(date.month()) - 1U;
        tm.tm_mday = unsigned(date.day());
        const auto hms = hh_mm_ss<seconds>(wholeSecs);
        tm.tm_hour = hms.hours().count();
        tm.tm_min = hms.minutes().count();
        tm.tm_sec = hms.seconds().count();
        tm.tm_isdst = later ? 0 : 1;
        std::time_t t = std::mktime(&tm);
        if (t == std::time_t(-1)) {
            tm.tm_isdst = -1;
            t = std::mktime(&tm);
        }
        return sys_time<Milliseconds>(seconds(t) + sub);
    });
}

static local_time<Milliseconds> sysToLocal(sys_time<Milliseconds> tp, Zone z)
{
    const std::string id = z ? z->id : "UTC";
    if (id == "UTC" || id == "Etc/UTC" || id == "GMT")
        return local_time<Milliseconds>(tp.time_since_epoch());

    const auto secs = floor<seconds>(tp);
    const Milliseconds sub = tp - secs;
    const std::time_t t = std::time_t(secs.time_since_epoch().count());
    return withTz(id, [&] {
        std::tm tm {};
        localtime_r(&t, &tm);
        const year_month_day ymd(year(tm.tm_year + 1900), month(unsigned(tm.tm_mon + 1)),
                                 day(unsigned(tm.tm_mday)));
        return local_days(ymd) + hours(tm.tm_hour) + minutes(tm.tm_min) + seconds(tm.tm_sec) + sub;
    });
}

Date DateTime::date() const
{
    return Date(floor<days>(sysToLocal(time, zone)));
}

Milliseconds DateTime::timeOfDay() const
{
    const local_time<Milliseconds> local = sysToLocal(time, zone);
    return local - floor<days>(local);
}

Zone systemZone()
{
    if (const char *tz = std::getenv("TZ"); tz && *tz && hasZoneData(tz))
        return internZone(tz);
    if (const auto etcTz = onyx::base::file::read("/etc/timezone")) {
        const std::string trimmed(onyx::base::strings::trimmed(*etcTz));
        if (!trimmed.empty() && hasZoneData(trimmed))
            return internZone(trimmed);
    }
    return internZone("UTC");
}

Zone zone(const std::string &id)
{
    if (id.empty() || !hasZoneData(id))
        return nullptr;
    return internZone(id);
}

DateTime currentDateTime()
{
    return {floor<Milliseconds>(system_clock::now()), systemZone()};
}

DateTime fromMSecsSinceEpoch(int64_t msecs, Zone zone)
{
    return {sys_time<Milliseconds>(Milliseconds(msecs)), zone};
}

DateTime at(Date date, Milliseconds timeOfDay, Zone zone, bool later)
{
    return {localToSys(date, timeOfDay, zone, later), zone};
}

Milliseconds timeOfDay(int hours, int minutes, int seconds)
{
    return std::chrono::hours(hours) + std::chrono::minutes(minutes) + std::chrono::seconds(seconds);
}

Position position(const DateTime &now, const TimesForDate &times)
{
    const Date today = now.date();
    const Times day = times(today);
    if (day.start == day.end)
        return {false, {}};

    const auto turnAt = [&now](Date date, Milliseconds time) {
        const DateTime turn = at(date, time, now.zone);
        // When the clocks go back, the first occurrence of a repeated time may have passed.
        return turn > now ? turn : at(date, time, now.zone, true);
    };
    const Milliseconds time = now.timeOfDay();
    const Date tomorrow = Date(sys_days(today) + days(1));
    if (day.start < day.end) {
        if (time < day.start)
            return {false, turnAt(today, day.start)};
        if (time < day.end)
            return {true, turnAt(today, day.end)};
        return {false, turnAt(tomorrow, times(tomorrow).start)};
    }
    if (time < day.end)
        return {true, turnAt(today, day.end)};
    if (time < day.start)
        return {false, turnAt(today, day.start)};
    return {true, turnAt(tomorrow, times(tomorrow).end)};
}

std::optional<SunTimes> sunTimes(Date date, double latitude, double longitude, Zone zone)
{
    // The fractional year, the equation of time in minutes and the solar
    // declination, from NOAA's General Solar Position Calculations.
    const int daysInYear = date.year().is_leap() ? 366 : 365;
    const int dayOfYear = int((sys_days(date) - sys_days(date.year() / January / 1)).count()) + 1;
    const double gamma = 2 * kPi / daysInYear * (dayOfYear - 1);
    const double equationOfTime = 229.18
            * (0.000075 + 0.001868 * std::cos(gamma) - 0.032077 * std::sin(gamma)
               - 0.014615 * std::cos(2 * gamma) - 0.040849 * std::sin(2 * gamma));
    const double declination = 0.006918 - 0.399912 * std::cos(gamma) + 0.070257 * std::sin(gamma)
            - 0.006758 * std::cos(2 * gamma) + 0.000907 * std::sin(2 * gamma)
            - 0.002697 * std::cos(3 * gamma) + 0.00148 * std::sin(3 * gamma);

    // The sun's centre 0.833° below the horizon allows for refraction and its radius.
    const double phi = radians(latitude);
    const double cosHourAngle = std::cos(radians(90.833)) / (std::cos(phi) * std::cos(declination))
            - std::tan(phi) * std::tan(declination);
    if (!(cosHourAngle >= -1 && cosHourAngle <= 1))
        return std::nullopt;
    const double hourAngle = std::acos(cosHourAngle) * 180.0 / kPi;

    // Minutes from UTC midnight, which may fall on the day before or after.
    const sys_time<Milliseconds> midnight = sys_days(date);
    const auto turnAt = [&](double minutes) {
        return DateTime {midnight + seconds(std::lround(minutes * 60)), zone};
    };
    return SunTimes {turnAt(720 - 4 * (longitude + hourAngle) - equationOfTime),
                     turnAt(720 - 4 * (longitude - hourAngle) - equationOfTime)};
}

std::vector<std::string> zoneTables()
{
    return {"/usr/share/zoneinfo/zone1970.tab", "/usr/share/zoneinfo/zone.tab"};
}

std::optional<Coordinates> zoneCoordinates(const std::string &zoneId,
                                           const std::vector<std::string> &tables)
{
    if (zoneId.empty())
        return std::nullopt;
    for (const std::string &path : tables) {
        const std::optional<std::string> contents = onyx::base::file::read(path);
        if (!contents)
            continue;
        for (const std::string_view rawLine : onyx::base::strings::splitViews(*contents, '\n')) {
            const std::string_view line = onyx::base::strings::trimmed(rawLine);
            if (line.empty() || line.front() == '#')
                continue;
            // Country codes, coordinates, zone, comment.
            const std::vector<std::string_view> fields = onyx::base::strings::splitViews(line, '\t');
            if (fields.size() < 3 || fields[2] != zoneId)
                continue;
            const std::string_view iso = fields[1];
            size_t split = 1;
            while (split < iso.size() && iso[split] != '+' && iso[split] != '-')
                ++split;
            const auto latitude = parseAngle(iso.substr(0, split), 2);
            const auto longitude = parseAngle(iso.substr(split), 3);
            if (latitude && longitude)
                return Coordinates {*latitude, *longitude};
        }
    }
    return std::nullopt;
}

} // namespace ScheduleUtils
