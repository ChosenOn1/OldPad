import Foundation

@main
struct EggScheduleTest {
    static func main() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let newYork = TimeZone(identifier: "America/New_York")!
        let iso = ISO8601DateFormatter()
        func instant(_ text: String) -> Date { iso.date(from: text)! }
        func moon(_ text: String, _ zone: TimeZone) -> Bool {
            EggSchedule.isMoonNight(instant(text), timeZone: zone)
        }

        // The 2026-12-24 01:28 UTC full moon belongs to Dec 23 in New York.
        precondition(!moon("2026-12-23T18:00:00+08:00", shanghai))
        precondition(!moon("2026-12-24T01:28:00Z", utc))
        precondition(!moon("2026-12-24T17:59:59+08:00", shanghai))
        precondition(moon("2026-12-24T18:00:00+08:00", shanghai))
        precondition(moon("2026-12-25T04:59:59+08:00", shanghai))
        precondition(!moon("2026-12-25T05:00:00+08:00", shanghai))
        precondition(moon("2026-12-23T18:00:00-05:00", newYork))
        precondition(!moon("2026-12-24T18:00:00-05:00", newYork))
        // The local year differs from the UTC year. DST advances during the second window.
        precondition(moon("2029-01-01T18:00:00+08:00", shanghai))
        precondition(!moon("2028-12-31T18:00:00+08:00", shanghai))
        precondition(moon("2031-03-08T18:00:00-05:00", newYork))
        precondition(moon("2031-03-09T04:59:59-04:00", newYork))
        precondition(!moon("2031-03-09T05:00:00-04:00", newYork))
        for (year, expected) in zip(2025...2032, [0, 13, 12, 13, 12, 12, 13, 0]) {
            let start = instant("\(year)-01-01T18:00:00Z")
            let end = instant("\(year + 1)-01-01T18:00:00Z")
            let nights = stride(from: start, to: end, by: 86400).filter {
                EggSchedule.isMoonNight($0, timeZone: utc)
            }
            precondition(nights.count == expected, "\(year) expected \(expected), got \(nights.count)")
        }

        let suite = "EggScheduleTest.\(UUID())"
        defer { UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite) }
        // Re-read the stored limits for every opening and check exact random draw counts.
        func draw(_ time: String, _ rolls: [Int], nap: Bool = true, peek: Bool = true) -> IconEgg? {
            var values = rolls.makeIterator()
            let result = EggSchedule.draw(at: instant(time), timeZone: newYork, canNap: nap,
                                          canPeek: peek, defaults: UserDefaults(suiteName: suite)!) {
                guard let value = values.next() else { fatalError("Unexpected draw at \(time)") }
                return value
            }
            precondition(values.next() == nil, "Missing draw at \(time) with \(rolls)")
            return result
        }
        let late = "2026-12-31T23:00:00-05:00"
        let early = "2027-01-01T04:59:59-05:00"
        precondition(draw("2026-12-31T22:59:59-05:00", [2]) == nil)
        precondition(draw(late, [], nap: false, peek: false) == nil)
        precondition(draw(late, [2], nap: false) == nil)
        precondition(draw(late, [20, 1]) == .kitten)
        precondition(draw(late, [99]) == nil)
        precondition(draw(early, [20, 2]) == nil)
        precondition(draw(early, [1]) == .kitten)
        precondition(draw(early, []) == nil)
        precondition(draw("2027-01-01T23:00:00-05:00", [19]) == .nap)
        precondition(draw("2027-01-02T00:00:00-05:00", [0]) == .kitten)
        precondition(draw("2027-01-02T04:59:59-05:00", []) == nil)
        precondition(draw("2027-01-03T05:00:00-05:00", [], peek: false) == nil)
        precondition(draw("2027-01-03T23:00:00-05:00", [0]) == .nap)
        // Repeated 01:30 in the fall is still one night and one calendar day.
        precondition(draw("2027-11-07T01:30:00-04:00", [0]) == .nap)
        precondition(draw("2027-11-07T01:30:00-05:00", [0]) == .kitten)
        precondition(draw("2027-11-07T01:30:00-05:00", []) == nil)
        print("PASS full moons, local date boundaries, DST, draw priority and persistent limits")
    }
}
