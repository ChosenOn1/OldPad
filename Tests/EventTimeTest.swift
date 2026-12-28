import Foundation

@main
struct EventTimeTest {
    @MainActor static func main() async {
        let suite = "EventTimeTest.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        if CommandLine.arguments.contains("--live") {
            let time = EventTime(periods: [{ date, _ in date..<date.addingTimeInterval(60) }], defaults: defaults)
            await time.panelDidOpen()!.value
            guard let date = time.currentDate else {
                print("SUBMAIL returned no usable time within 3 seconds")
                exit(1)
            }
            precondition(time.panelDidOpen() == nil)
            print("HTTPS UTC:", date, "second opening used the same sample")
            return
        }
        checkResponse()
        let zone = TimeZone(identifier: "America/Los_Angeles")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func march(_ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 3, day: day))!
        }
        let period: EventTime.Period = { _, tz in
            precondition(tz == zone)
            return march(11)..<march(12)
        }
        let always: EventTime.Period = { _, _ in march(1)..<march(31) }
        var local = march(11)
        var tick = ContinuousClock.now
        var reply: Date?
        var requests = 0
        func make(_ periods: [EventTime.Period]) -> EventTime {
            EventTime(periods: periods, defaults: defaults, localDate: { local }, instant: { tick }) {
                requests += 1
                return reply
            }
        }

        // In this zone the three days before March 11 span only 71 hours.
        precondition(make([]).panelDidOpen() == nil)
        let first = make([period])
        local = march(8).addingTimeInterval(-1)
        precondition(first.panelDidOpen(timeZone: zone) == nil)
        local = march(8)
        await first.panelDidOpen(timeZone: zone)!.value
        precondition(requests == 1 && first.currentDate == nil)
        let last = make([period])
        local = march(15)
        precondition(last.panelDidOpen(timeZone: zone) == nil)
        local = march(15).addingTimeInterval(-1)
        await last.panelDidOpen(timeZone: zone)!.value
        precondition(requests == 2)

        let server = march(11)
        reply = server
        let live = make([always])
        let cancelled = live.panelDidOpen()!
        cancelled.cancel()
        await cancelled.value
        precondition(live.currentDate == nil)
        let pending = live.panelDidOpen()!
        precondition(live.panelDidOpen() == nil && live.currentDate == nil)
        await pending.value
        precondition(requests == 3 && live.currentDate == server)
        local = march(5)
        tick += .seconds(72 * 3600 - 1)
        precondition(live.currentDate == server.addingTimeInterval(72 * 3600 - 1))
        precondition(live.panelDidOpen() == nil)
        tick += .seconds(1)
        precondition(live.currentDate == nil)
        reply = nil
        await live.panelDidOpen()!.value
        precondition(live.currentDate == nil)

        // A new process must try HTTPS before using the saved date offline.
        local = march(13)
        let offline = make([always])
        precondition(offline.currentDate == nil)
        let attempt = offline.panelDidOpen()!
        precondition(offline.currentDate == nil)
        await attempt.value
        precondition(offline.currentDate == local)
        local = server.addingTimeInterval(-1)
        precondition(offline.currentDate == nil)
        local = server
        precondition(offline.currentDate == local)
        local = march(14)
        precondition(offline.currentDate == nil)
        for hours in [1, 5, 5] {
            tick += .seconds(hours * 3600 - 1)
            precondition(offline.panelDidOpen() == nil)
            tick += .seconds(1)
            await offline.panelDidOpen()!.value
            precondition(offline.currentDate == nil)
        }
        let timeout = EventTime(periods: [always], defaults: defaults, localDate: { local }, instant: { tick }) {
            tick += .seconds(3)
            return march(14)
        }
        await timeout.panelDidOpen()!.value
        precondition(timeout.currentDate == nil)
        let restart = make([always])
        await restart.panelDidOpen()!.value
        precondition(restart.currentDate == nil, "Offline visits must not extend the original window")

        tick += .seconds(5 * 3600)
        reply = march(14)
        await offline.panelDidOpen()!.value
        precondition(offline.currentDate == reply)
        tick += .seconds(72 * 3600)
        reply = nil
        await offline.panelDidOpen()!.value
        tick += .seconds(3600)
        await offline.panelDidOpen()!.value // A success reset the backoff.

        // Complete the cancelled request after a newer success.
        var late: CheckedContinuation<Date?, Never>?
        let (started, signal) = AsyncStream<Void>.makeStream()
        let clock = EventTime(periods: [always], defaults: defaults, localDate: { local }, instant: { tick }) {
            if late != nil { return server }
            return await withCheckedContinuation {
                late = $0
                signal.yield(())
            }
        }
        let old = clock.panelDidOpen()!
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        clock.cancel()
        await clock.panelDidOpen()!.value
        late!.resume(returning: march(20))
        await old.value
        precondition(clock.currentDate == server)
        print("EventTimeTest passed")
    }

    private static func checkResponse() {
        let json = #"{"timestamp":1798299693}"#
        func decode(_ text: String, status: Int = 200, age: String = "0") -> Date? {
            let response = HTTPURLResponse(url: UTCRequest.endpoint, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json; charset=utf-8", "Age": age])!
            return UTCRequest.decode(Data(text.utf8), response: response)
        }
        let expected = ISO8601DateFormatter().date(from: "2026-12-26T15:41:33Z")!
        precondition(decode(json) == expected)
        precondition(decode(json, status: 403) == nil && decode(json, age: "300") == nil)
        precondition(decode("{}") == nil && decode("error") == nil)
        precondition(decode(#"{"timestamp":0}"#) == nil)
        precondition(decode(#"{"timestamp":1798299693000}"#) == nil)
        precondition(decode(#"{"timestamp":"1798299693"}"#) == nil)
    }
}
