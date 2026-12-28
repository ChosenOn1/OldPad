import Foundation

/// Resolve whole eggs before rolling any probabilities. An exclusive theme
/// keeps its place even if this opening has no suitable icon or misses a roll.
enum EggKind: CaseIterable, Hashable {
    case theme, festivalMarker, dailyIcon, moon

    static func selected(from candidates: Set<EggKind>) -> Set<EggKind> {
        if candidates.contains(.theme) { return [.theme] }
        if candidates.contains(.festivalMarker) { return candidates.subtracting([.moon]) }
        return candidates
    }

    static func selected(for festival: Festival?) -> Set<EggKind> {
        var candidates: Set<EggKind> = [.dailyIcon, .moon]
        if let festival { candidates.insert(festival.kind) }
        return selected(from: candidates)
    }
}

enum Festival: String, CaseIterable {
    case newYear, springFestival, dragonBoat, midAutumn, halloween, christmas
    case valentine, women, fools, children, fathers, mothers

    #if DEBUG || OLDPAD_QA
    var name: String {
        switch self {
        case .newYear: return "元旦"
        case .springFestival: return "春节"
        case .dragonBoat: return "端午节"
        case .midAutumn: return "中秋节"
        case .halloween: return "万圣节"
        case .christmas: return "圣诞节"
        case .valentine: return "情人节"
        case .women: return "妇女节"
        case .fools: return "愚人节"
        case .children: return "儿童节"
        case .fathers: return "父亲节"
        case .mothers: return "母亲节"
        }
    }
    #endif

    var kind: EggKind {
        switch self {
        case .newYear, .springFestival, .dragonBoat, .midAutumn, .halloween, .christmas: return .theme
        case .valentine, .women, .fools, .children, .fathers, .mothers: return .festivalMarker
        }
    }

    var isTheme: Bool { kind == .theme }
    var hasMarker: Bool { !isTheme || self == .dragonBoat || self == .midAutumn || self == .christmas }

    private struct Window {
        let festival: Festival
        let dates: Range<Date>

        func distance(to date: Date, in zone: TimeZone) -> TimeInterval {
            if dates.contains(date) { return 0 }
            // Compare local clock distances because EventTime adds calendar days, even across DST.
            let boundary = date < dates.lowerBound ? dates.lowerBound : dates.upperBound
            let shift = zone.secondsFromGMT(for: boundary) - zone.secondsFromGMT(for: date)
            return abs(boundary.timeIntervalSince(date) + Double(shift))
        }
    }

    /// Display and network-time eligibility share the same half-open local intervals.
    private static func windows(near date: Date, in zone: TimeZone) -> [Window] {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = zone
        let year = gregorian.component(.year, from: date)
        func civil(_ month: Int, _ day: Int, nextYear: Bool = false) -> Date? {
            gregorian.date(from: DateComponents(year: year + (nextYear ? 1 : 0), month: month, day: day))
        }
        func sunday(_ month: Int, _ ordinal: Int) -> Date? {
            gregorian.date(from: DateComponents(year: year, month: month, weekday: 1, weekdayOrdinal: ordinal))
        }
        // March 1 is always in the lunar year that began this Gregorian year.
        var lunar = Calendar(identifier: .chinese)
        lunar.timeZone = zone
        func lunarDay(_ month: Int, _ day: Int) -> Date? {
            guard let march = civil(3, 1) else { return nil }
            var components = lunar.dateComponents([.era, .year], from: march)
            components.month = month
            components.day = day
            components.isLeapMonth = false
            return lunar.date(from: components)
        }

        var result = [Window]()
        func add(_ festival: Festival, _ date: Date?, eve: Int? = nil, days: Int = 1) {
            guard let date, let after = gregorian.date(byAdding: .day, value: days, to: date) else { return }
            var start = gregorian.startOfDay(for: date)
            if let hour = eve {
                guard let previous = gregorian.date(byAdding: .day, value: -1, to: date),
                      let evening = gregorian.date(bySettingHour: hour, minute: 0, second: 0, of: previous) else { return }
                start = evening
            }
            let end = gregorian.startOfDay(for: after)
            guard start < end else { return }
            result.append(Window(festival: festival, dates: start..<end))
        }
        // Include both sides of the year boundary, also for the ±3-day fetch window.
        add(.newYear, civil(1, 1), eve: 18)
        add(.newYear, civil(1, 1, nextYear: true), eve: 18)
        add(.springFestival, lunarDay(1, 1), eve: 0, days: 6)
        add(.dragonBoat, lunarDay(5, 5))
        add(.midAutumn, lunarDay(8, 15))
        add(.halloween, civil(10, 31))
        add(.christmas, civil(12, 25), eve: 18)
        add(.valentine, civil(2, 14))
        add(.women, civil(3, 8))
        add(.fools, civil(4, 1))
        add(.children, civil(6, 1))
        add(.fathers, sunday(6, 3))
        add(.mothers, sunday(5, 2))
        return result
    }

    static func active(at date: Date, timeZone: TimeZone = .current) -> Festival? {
        let hits = windows(near: date, in: timeZone).filter { $0.dates.contains(date) }
        let selected = EggKind.selected(from: Set(hits.map { $0.festival.kind }))
        return hits.first { selected.contains($0.festival.kind) }?.festival
    }

    static func periods(_ date: Date, _ zone: TimeZone) -> Range<Date>? {
        let windows = windows(near: date, in: zone)
        if let active = windows.first(where: { $0.dates.contains(date) }) { return active.dates }
        return windows.min {
            let a = $0.distance(to: date, in: zone), b = $1.distance(to: date, in: zone)
            // At a shared margin the previous window excludes its end, the next includes its start.
            return a == b ? $0.dates.lowerBound > $1.dates.lowerBound : a < b
        }?.dates
    }

    private func springDay(_ date: Date, _ zone: TimeZone) -> Int {
        var lunar = Calendar(identifier: .chinese)
        lunar.timeZone = zone
        let parts = lunar.dateComponents([.month, .day], from: date)
        return parts.month == 1 ? parts.day ?? 0 : 0 // Eve is day zero.
    }

    #if DEBUG || OLDPAD_QA
    func title(at date: Date, timeZone: TimeZone = .current) -> String {
        switch self {
        case .springFestival:
            let days = ["除夕", "正月初一", "正月初二", "正月初三", "正月初四", "正月初五", "正月初六"]
            let index = springDay(date, timeZone)
            return days.indices.contains(index) ? name + " · " + days[index] : name
        case .dragonBoat: return name + " · 五月初五"
        case .midAutumn: return name + " · 八月十五"
        default: return name
        }
    }
    #endif

    func fireworksDuration(at date: Date, timeZone: TimeZone = .current) -> TimeInterval {
        if self == .newYear { return 4 }
        return self == .springFestival && springDay(date, timeZone) <= 3 ? 5 : 0
    }

    func lightFireworks(at date: Date, timeZone: TimeZone = .current) -> Bool {
        self == .springFestival && (2...3).contains(springDay(date, timeZone))
    }

    /// Only called after resolving a usable target for the first pumpkin.
    static func shouldShowPumpkins(at date: Date, defaults: UserDefaults, timeZone: TimeZone = .current,
                                   roll: () -> Int = { Int.random(in: 0..<100) }) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let year = calendar.component(.year, from: date)
        let key = "OldPad.lastPumpkinYear"
        if defaults.integer(forKey: key) == year { return roll() < 20 }
        defaults.set(year, forKey: key)
        return true
    }
}

#if DEBUG || OLDPAD_QA
/// A simulated opening uses its own defaults suite for all probability limits.
/// The lock and suite survive relaunch. Re-locking starts a fresh test run.
enum FestivalClock {
    private static let key = "OldPad.festivalClock"

    private static func lock(in defaults: UserDefaults) -> (date: Date, suite: String, counters: UserDefaults)? {
        guard let stored = defaults.dictionary(forKey: key),
              let date = stored["date"] as? Date, date.timeIntervalSince1970.isFinite,
              let value = stored["id"] as? String, let id = UUID(uuidString: value) else { return nil }
        let suite = "OldPad.festivalCounters." + id.uuidString
        guard let counters = UserDefaults(suiteName: suite) else { return nil }
        return (date, suite, counters)
    }

    static func locked(in defaults: UserDefaults) -> Date? { lock(in: defaults)?.date }

    static func set(_ date: Date?, in defaults: UserDefaults) {
        if let old = lock(in: defaults) { defaults.removePersistentDomain(forName: old.suite) }
        if let date {
            defaults.set(["date": date, "id": UUID().uuidString], forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    static func counters(in defaults: UserDefaults) -> UserDefaults {
        lock(in: defaults)?.counters ?? defaults
    }
}
#endif
