import Foundation

@main
enum GestureDetectionTest {
    static func main() {
        func detect(_ major: Int, apps: Any? = nil, legacy: Any? = nil, desktop: Any? = nil,
                    builtIn: Any? = nil, external: Any? = nil) -> GestureDetection {
            GestureDetection.read(majorVersion: major) { domain, key in
                switch (domain, key) {
                case ("com.apple.spotlight", "trackpadAppBrowseEnabled"): return apps
                case ("com.apple.dock", "showLaunchpadGestureEnabled"): return legacy
                case ("com.apple.dock", "showDesktopGestureEnabled"): return desktop
                case ("com.apple.AppleMultitouchTrackpad", "TrackpadFourFingerPinchGesture"): return builtIn
                case ("com.apple.driver.AppleBluetoothMultitouch.trackpad", "TrackpadFourFingerPinchGesture"): return external
                default: preconditionFailure("Unexpected system preference")
                }
            }
        }

        let unknown = GestureDetection(pinch: nil, spread: nil)
        let desktopOnly = GestureDetection(pinch: false, spread: true)
        precondition(detect(14, legacy: 0, desktop: 1, builtIn: 2) == desktopOnly)
        precondition(detect(15, apps: false, legacy: true, desktop: false) == GestureDetection(pinch: true, spread: false))
        precondition(detect(26, legacy: true, desktop: true, builtIn: 2) == GestureDetection(pinch: nil, spread: true))
        precondition(detect(26, apps: false, desktop: true) == desktopOnly)
        precondition(detect(27, apps: false, legacy: true, desktop: true, builtIn: 2, external: 2) == desktopOnly)
        precondition(detect(27, apps: true, legacy: false, desktop: true) == GestureDetection(pinch: true, spread: true))
        precondition(detect(27) == unknown)
        precondition(detect(27, builtIn: 2, external: 2) == unknown)
        precondition(detect(27, apps: "true", desktop: 2) == unknown)
        precondition(detect(27, apps: true, builtIn: 0, external: 2) == unknown)
        precondition(detect(27, apps: true, external: 8) == unknown)
        precondition(detect(27, apps: false, desktop: false, builtIn: 0) == GestureDetection(pinch: false, spread: false))
        print("Independent pinch and spread preferences, OS migration and unknown gesture states passed")
    }
}
