import AppKit

@main
struct IconBankTest {
    @MainActor
    private static func image(_ bank: IconBank) async -> CGImage {
        let app = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        return await withCheckedContinuation { continuation in
            bank.request(app, priority: true) { continuation.resume(returning: $0) }
        }
    }

    @MainActor
    static func main() async throws {
        let idle = IconBank()
        let reopened = IconBank()
        let first = await image(idle)
        let second = await image(reopened)

        for bank in [idle, reopened] {
            bank.stop()
            bank.discardAfterDismissal()
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        // Rebuilding the deck starts a generation even if all icons are cached.
        reopened.stop()
        let immediate = await image(reopened)
        precondition(immediate === second, "immediate reopen missed the cache")

        try await Task.sleep(nanoseconds: 3_400_000_000)
        let fresh = await image(idle)
        let stillVisible = await image(reopened)
        precondition(fresh !== first, "inactivity did not clear the cache")
        precondition(stillVisible === second, "stale cleanup affected the new page")
        print("Idle eviction and quick reopen tests passed")
    }
}
