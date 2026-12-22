import Foundation

/// The system's two directions are independent. Missing keys have no reliable
/// default across OS versions, so only an explicit true should trigger a hint.
struct GestureDetection: Equatable, Sendable {
    var pinch: Bool?
    var spread: Bool?

    static func read() -> GestureDetection {
        read(majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion) { domain, key in
            CFPreferencesCopyAppValue(key as CFString, domain as CFString)
        }
    }

    static func read(majorVersion: Int, value: (String, String) -> Any?) -> GestureDetection {
        func flag(_ domain: String, _ key: String) -> Bool? {
            guard let number = value(domain, key) as? NSNumber, number == 0 || number == 1 else { return nil }
            return number.boolValue
        }

        // 2 enables four-finger recognition for either direction. It cannot
        // establish which action is enabled. Disagreeing devices, an explicit
        // disable, or an unknown mode make a positive action inconclusive.
        let domains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
        let ambiguous = domains.contains { domain in
            guard let mode = value(domain, "TrackpadFourFingerPinchGesture") else { return false }
            return (mode as? NSNumber) != 2
        }
        func effective(_ enabled: Bool?) -> Bool? {
            enabled == true && ambiguous ? nil : enabled
        }

        // Older systems use Launchpad. Spotlight may have no independent
        // switch on macOS 26. Never fall back to a legacy key left by migration.
        let pinch = majorVersion >= 26
            ? flag("com.apple.spotlight", "trackpadAppBrowseEnabled")
            : flag("com.apple.dock", "showLaunchpadGestureEnabled")
        let spread = flag("com.apple.dock", "showDesktopGestureEnabled")
        return GestureDetection(pinch: effective(pinch), spread: effective(spread))
    }
}
