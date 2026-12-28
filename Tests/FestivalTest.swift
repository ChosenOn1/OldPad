import Foundation

@main
struct FestivalTest {
    @MainActor
    static func main() async {
        let iso = ISO8601DateFormatter()
        func instant(_ text: String) -> Date { iso.date(from: text)! }
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let newYork = TimeZone(identifier: "America/New_York")!
        let west = TimeZone(identifier: "Pacific/Honolulu")!
        let east = TimeZone(identifier: "Pacific/Kiritimati")!
        let cases: [(Festival, String, String)] = [
            (.newYear, "2026-12-31T18:00:00+08:00", "2027-01-02T00:00:00+08:00"),
            (.springFestival, "2027-02-05T00:00:00+08:00", "2027-02-12T00:00:00+08:00"),
            (.dragonBoat, "2027-06-09T00:00:00+08:00", "2027-06-10T00:00:00+08:00"),
            (.midAutumn, "2027-09-15T00:00:00+08:00", "2027-09-16T00:00:00+08:00"),
            (.halloween, "2027-10-31T00:00:00+08:00", "2027-11-01T00:00:00+08:00"),
            (.christmas, "2027-12-24T18:00:00+08:00", "2027-12-26T00:00:00+08:00"),
            (.valentine, "2027-02-14T00:00:00+08:00", "2027-02-15T00:00:00+08:00"),
            (.women, "2027-03-08T00:00:00+08:00", "2027-03-09T00:00:00+08:00"),
            (.fools, "2027-04-01T00:00:00+08:00", "2027-04-02T00:00:00+08:00"),
            (.children, "2027-06-01T00:00:00+08:00", "2027-06-02T00:00:00+08:00"),
            (.fathers, "2027-06-20T00:00:00+08:00", "2027-06-21T00:00:00+08:00"),
            (.mothers, "2027-05-09T00:00:00+08:00", "2027-05-10T00:00:00+08:00")
        ]
        precondition(Set(cases.map { $0.0 }) == Set(Festival.allCases))
        for (festival, lower, upper) in cases {
            let start = instant(lower), end = instant(upper)
            for t in [start, end - 1] {
                precondition(Festival.active(at: t, timeZone: shanghai) == festival, festival.name)
                precondition(Festival.periods(t, shanghai) == start..<end, festival.name)
            }
            for t in [start - 1, end] {
                precondition(Festival.active(at: t, timeZone: shanghai) == nil, festival.name)
            }
            precondition(festival.hasMarker == ![.newYear, .springFestival, .halloween].contains(festival))
        }
        // The lunar and Gregorian dates both follow the local day, including
        // the two extremes of the international date line and a 23-hour day.
        let westStart = instant("2027-02-05T00:00:00-10:00")
        let eastStart = instant("2027-02-05T00:00:00+14:00")
        precondition(Festival.active(at: eastStart, timeZone: west) == nil)
        precondition(Festival.active(at: eastStart, timeZone: east) == .springFestival)
        precondition(Festival.active(at: westStart, timeZone: west) == .springFestival)
        let march = instant("2026-03-08T00:00:00-05:00")
        precondition(Festival.periods(march, newYork) == march..<(march + 23 * 3600))
        // A normal fifth month followed by a leap fifth month.
        precondition(Festival.active(at: instant("2028-05-28T12:00:00+08:00"), timeZone: shanghai) == .dragonBoat)
        precondition(Festival.active(at: instant("2028-06-27T12:00:00+08:00"), timeZone: shanghai) == nil)
        precondition(Festival.active(at: instant("2052-10-07T12:00:00+08:00"), timeZone: shanghai) == nil)
        precondition(Festival.active(at: instant("2029-02-14T16:00:00+08:00"), timeZone: shanghai) == .springFestival)
        precondition(Festival.active(at: instant("2033-06-01T10:00:00+08:00"), timeZone: shanghai) == .dragonBoat)
        for mask in 0..<16 {
            let candidates = Set(EggKind.allCases.enumerated().compactMap { mask & (1 << $0.offset) == 0 ? nil : $0.element })
            let result = EggKind.selected(from: candidates)
            if candidates.contains(.theme) {
                precondition(result == [.theme])
            } else {
                precondition(result.contains(.dailyIcon) == candidates.contains(.dailyIcon))
                precondition(result.contains(.festivalMarker) == candidates.contains(.festivalMarker))
                precondition(result.contains(.moon) == (candidates.contains(.moon) && !candidates.contains(.festivalMarker)))
            }
        }
        precondition(EggKind.selected(for: .halloween) == [.theme])
        precondition(EggKind.selected(for: .children) == [.festivalMarker, .dailyIcon])
        precondition(EggKind.selected(for: nil) == [.dailyIcon, .moon])
        precondition(Festival.springFestival.title(at: eastStart, timeZone: east) == "春节 · 除夕")
        precondition(Festival.springFestival.title(at: eastStart + 86400, timeZone: east) == "春节 · 正月初一")
        for offset in 0...6 {
            let date = eastStart + Double(offset * 86400)
            let theme = Festival.springFestival
            precondition(theme.fireworksDuration(at: date, timeZone: east) == (offset <= 3 ? 5 : 0))
            precondition(theme.lightFireworks(at: date, timeZone: east) == (2...3).contains(offset))
        }
        precondition(Festival.newYear.fireworksDuration(at: instant(cases[0].1)) == 4)

        let suite = "OldPad.FestivalTest.\(UUID())"
        let preferences = UserDefaults(suiteName: suite)!
        defer {
            FestivalClock.set(nil, in: preferences)
            preferences.removePersistentDomain(forName: suite)
        }
        // No real clock or endpoint. Allow a check only within the documented
        // local calendar-day margins. Locking never mutates the last sample.
        var requests = 0
        for (text, allowed) in [("2026-12-21T17:59:59+08:00", false),
                                ("2026-12-21T18:00:00+08:00", true),
                                ("2026-12-28T17:59:59+08:00", true), // still in the Christmas post-window
                                ("2026-12-28T18:00:00+08:00", true),
                                ("2027-01-04T23:59:59+08:00", true),
                                ("2027-01-05T00:00:00+08:00", false),
                                // June 10 Dragon Boat and June 17 Father's Day just touch after padding.
                                ("2035-06-14T00:00:00+08:00", true)] {
            let date = instant(text)
            let clock = EventTime(periods: [Festival.periods], defaults: preferences, localDate: { date },
                                  fetch: { requests += 1; return date })
            let task = clock.panelDidOpen(timeZone: shanghai)
            precondition((task != nil) == allowed, text)
            await task?.value
            precondition((clock.currentDate != nil) == allowed)
        }
        precondition(requests == 5)
        let sample = preferences.object(forKey: "OldPad.lastNetworkTime") as? Date
        let halloween = instant("2027-10-31T23:01:00+08:00")
        func pumpkins(_ roll: Int) -> Bool {
            Festival.shouldShowPumpkins(at: halloween, defaults: FestivalClock.counters(in: preferences),
                                       timeZone: shanghai, roll: { roll })
        }
        precondition(pumpkins(99) && !pumpkins(20) && pumpkins(19))
        FestivalClock.set(halloween, in: preferences)
        precondition(pumpkins(99))
        let reopened = UserDefaults(suiteName: suite)!
        precondition(FestivalClock.locked(in: reopened) == halloween)
        precondition(!Festival.shouldShowPumpkins(at: halloween, defaults: FestivalClock.counters(in: reopened),
                                                 timeZone: shanghai, roll: { 99 }))
        func draw() -> IconEgg? {
            EggSchedule.draw(at: halloween, timeZone: shanghai, canNap: true, canPeek: true,
                             defaults: FestivalClock.counters(in: preferences), roll: { 0 })
        }
        precondition(draw() == .nap && draw() == .kitten && draw() == nil)
        let previous = FestivalClock.counters(in: preferences)
        previous.set(true, forKey: "FestivalTest.hasCounter")
        FestivalClock.set(halloween, in: preferences)
        precondition(!previous.bool(forKey: "FestivalTest.hasCounter"))
        precondition(draw() == .nap && pumpkins(99))
        let current = FestivalClock.counters(in: preferences)
        current.set(true, forKey: "FestivalTest.hasCounter")
        FestivalClock.set(nil, in: preferences)
        precondition(!current.bool(forKey: "FestivalTest.hasCounter"))
        precondition(FestivalClock.locked(in: preferences) == nil && FestivalClock.counters(in: preferences) === preferences)
        precondition(!pumpkins(99) && draw() == .nap)
        precondition(preferences.object(forKey: "OldPad.lastNetworkTime") as? Date == sample)
        print("PASS 12 festivals, lunar leap months, DST, time windows, 16 priority combinations, fireworks and isolated clocks")
    }
}
