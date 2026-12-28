import Foundation

enum IconEgg: Equatable {
    case nap, kitten
}

struct EggSchedule {
    // US Naval Observatory, phases marked Full Moon, UTC Unix seconds at minute precision.
    // Append complete years from https://aa.usno.navy.mil/api/moon/phases/year?year=2031
    private static let fullMoons: [TimeInterval] = [
        // 2026
        1767434580, 1769983740, 1772537880, 1775095920, 1777656180,
        1780217100, 1782777360, 1785335760, 1787890680, 1790441340,
        1792987920, 1795531980, 1798075680,
        // 2027
        1800620220, 1803165780, 1805712240, 1808260020, 1810810740,
        1813365840, 1815925500, 1818487740, 1821049380, 1823608020,
        1826162760, 1828714140,
        // 2028
        1831262580, 1833807840, 1836349560, 1838888760, 1841428140,
        1843970940, 1846519860, 1849075800, 1851637620, 1854203100,
        1856769420, 1859334000, 1861894080,
        // 2029
        1864447380, 1866993000, 1869531960, 1872067020, 1874601420,
        1877138520, 1879680960, 1882230660, 1884788940, 1887355620,
        1889928180, 1892501160,
        // 2030
        1895068440, 1897626000, 1900173360, 1902712800, 1905247140,
        1907779260, 1910311920, 1912848240, 1915391880, 1917946020,
        1920511800, 1923086400,
        // 2031
        1925663160, 1928234760, 1930796940, 1933348860, 1935891600,
        1938427080, 1940958060, 1943487900, 1946020800, 1948561080,
        1951111920, 1953674280, 1956245580,
    ]

    private static let stateKey = "OldPad.eggSchedule.v1"

    // Keep the local calendar label across launches and time-zone changes.
    // The day ordinal in the era can change at UTC midnight.
    private static func dayID(_ date: Date, in calendar: Calendar) -> Int? {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return year * 10000 + month * 100 + day
    }

    // Before 05:00 the night belongs to the previous local day. Use calendar
    // days so a DST change does not shift either end of the display window.
    private static func night(of date: Date, from startHour: Int, in calendar: Calendar) -> Date? {
        let hour = calendar.component(.hour, from: date)
        if hour < 5 { return calendar.date(byAdding: .day, value: -1, to: date) }
        return hour >= startHour ? date : nil
    }

    static func isMoonNight(_ date: Date, timeZone: TimeZone = .current) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let evening = night(of: date, from: 18, in: calendar),
              let day = calendar.dateInterval(of: .day, for: evening) else { return false }
        let start = day.start.timeIntervalSince1970, end = day.end.timeIntervalSince1970
        return fullMoons.contains { start <= $0 && $0 < end }
    }

    // Check the more expensive geometry only while an effect is eligible.
    static func draw(at date: Date, timeZone: TimeZone = .current,
                     canNap: @autoclosure () -> Bool, canPeek: @autoclosure () -> Bool,
                     defaults: UserDefaults = .standard,
                     roll: () -> Int = { Int.random(in: 0..<100) }) -> IconEgg? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let saved = defaults.dictionary(forKey: stateKey) as? [String: Int] ?? [:]
        var state = saved
        var result: IconEgg?
        if let evening = night(of: date, from: 23, in: calendar),
           let nightID = dayID(evening, in: calendar) {
            let remaining = saved["night"] == nightID ? saved["remaining"] ?? 0 : 3
            if remaining > 0 && canNap() {
                if roll() < 20 { result = .nap }
                state["night"] = nightID
                state["remaining"] = result == .nap ? 0 : remaining - 1
            }
        }
        if result == nil, let today = dayID(date, in: calendar),
           saved["kitten"] != today, canPeek(), roll() < 2 {
            result = .kitten
            state["kitten"] = today
        }
        if state != saved { defaults.set(state, forKey: stateKey) }
        return result
    }
}
