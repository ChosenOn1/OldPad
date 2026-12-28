import Foundation

/// A period supplies its local start and exclusive end for the current opening.
/// The extra days only allow a time request. They do not extend the event.
@MainActor
final class EventTime {
    typealias Period = (Date, TimeZone) -> Range<Date>?
    private static let savedTime = "OldPad.lastNetworkTime"
    private static let lifetime: TimeInterval = 72 * 3600
    private let periods: [Period]
    private let defaults: UserDefaults
    private let localDate: () -> Date
    private let instant: () -> ContinuousClock.Instant
    private let fetch: () async -> Date?
    private var sample: (date: Date, at: ContinuousClock.Instant)?
    private var retryAfter: ContinuousClock.Instant?
    private var pending: Task<Void, Never>?
    private var generation = 0

    init(periods: [Period], defaults: UserDefaults = .standard,
         localDate: @escaping () -> Date = Date.init,
         instant: @escaping () -> ContinuousClock.Instant = { .now },
         fetch: @escaping () async -> Date? = UTCRequest.fetch) {
        self.periods = periods
        self.defaults = defaults
        self.localDate = localDate
        self.instant = instant
        self.fetch = fetch
    }

    /// Reading the time never starts a request. Only a failed attempt permits
    /// the local clock, bounded by the last network sample across relaunches.
    var currentDate: Date? {
        if let sample, let age = age(of: sample.at) {
            return sample.date.addingTimeInterval(age)
        }
        guard pending == nil, retryAfter != nil,
              let saved = defaults.object(forKey: Self.savedTime) as? Date else { return nil }
        let local = localDate()
        return (0..<Self.lifetime).contains(local.timeIntervalSince(saved)) ? local : nil
    }

    private func age(of start: ContinuousClock.Instant) -> TimeInterval? {
        let elapsed = start.duration(to: instant())
        guard elapsed >= .zero, elapsed < .seconds(Self.lifetime) else { return nil }
        let parts = elapsed.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    @discardableResult
    func panelDidOpen(timeZone: TimeZone = .current) -> Task<Void, Never>? {
        guard !periods.isEmpty, pending == nil else { return nil }
        if let sample, age(of: sample.at) != nil { return nil }
        if let retryAfter, instant() < retryAfter { return nil }

        let local = localDate()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard periods.contains(where: { period in
            guard let dates = period(local, timeZone), !dates.isEmpty,
                  let start = calendar.date(byAdding: .day, value: -3, to: dates.lowerBound),
                  let end = calendar.date(byAdding: .day, value: 3, to: dates.upperBound) else { return false }
            return (start..<end).contains(local)
        }) else { return nil }

        let start = instant()
        generation += 1
        pending = Task { [weak self, fetch, generation] in
            let result = Task.isCancelled ? nil : await fetch()
            guard let self, self.generation == generation else { return }
            pending = nil
            guard !Task.isCancelled else { return }
            let now = instant()
            // A response queued before sleep can arrive long after its deadline.
            if let date = result, start.duration(to: now) < .seconds(UTCRequest.timeout) {
                sample = (date, now)
                retryAfter = nil
                defaults.set(date, forKey: Self.savedTime)
            } else {
                retryAfter = now.advanced(by: .seconds(retryAfter == nil ? 3600 : 5 * 3600))
            }
        }
        return pending
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

/// All requests use UTC. No client time zone, credentials or cookies are sent.
final class UTCRequest: NSObject, URLSessionTaskDelegate {
    static let timeout: TimeInterval = 3
    static let endpoint = URL(string: "https://api.mysubmail.com/service/timestamp.json")!

    private struct Response: Decodable {
        let timestamp: Int64
    }

    static func fetch() async -> Date? {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: UTCRequest())
            var data = Data()
            for try await byte in bytes {
                guard data.count < 4096 else { return nil }
                data.append(byte)
            }
            return decode(data, response: response)
        } catch {
            return nil
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func decode(_ data: Data, response: URLResponse) -> Date? {
        guard let http = response as? HTTPURLResponse, http.url == endpoint, http.statusCode == 200,
              http.mimeType == "application/json", (http.value(forHTTPHeaderField: "Age") ?? "0") == "0",
              let utc = try? JSONDecoder().decode(Response.self, from: data),
              // Accept modern Unix seconds, rejecting zero and millisecond values
              // without comparing to a possibly incorrect system clock.
              (1_000_000_000...9_999_999_999).contains(utc.timestamp) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(utc.timestamp))
    }
}
