@main
struct WindowTestModeTest {
    static func main() {
        for mode in WindowTestMode.allCases {
            precondition(WindowTestMode.parse([mode.rawValue]) == mode)
        }
        for args in [[], ["--no-capture"], ["--group-lauch"], ["--all", "--promtps"],
                     ["--gestures", "--all"], ["--startup", "--settings"], ["--paging", "--paging"],
                     ["--memory", "--stress"], ["--internal", "--external", "--menu-cover"],
                     ["--gestures", "--require-metal", "--force-ca"], ["--gestures", "--icon-reuse"],
                     ["--startup", "--recovery", "--after-update"], ["--settings", "-LastPage", "--all"]] {
            precondition(WindowTestMode.parse(args) == nil, "Unexpectedly accepted \(args)")
        }
        let defaults = ["-LastPage", "0", "-DisablePinch", "YES", "-DisableFiveFingerPinch", "YES"]
        precondition(WindowTestMode.parse(["--internal", "--install-scan", "--no-capture"] + defaults) == .installScan)
        precondition(WindowTestMode.parse(["--gestures", "--require-metal", "--check-textures"]) == .gestures)
        precondition(WindowTestMode.parse(["--paging", "--settle-refresh", "--compare-indicator"]) == .paging)
        precondition(WindowTestMode.parse(["--startup", "--after-update", "--expect-silent"]) == .startup)
        precondition(WindowTestMode.parse(["--eggs", "--kitten", "--moon", "-EggRow", "1", "-EggColumn", "6"]) == .eggs)
        precondition(WindowTestMode.parse(["--eggs", "--nap", "-EggRow", "3"]) == .eggs)
        precondition(WindowTestMode.parse(["--eggs", "--nap", "--kitten"]) == nil)
        precondition(WindowTestMode.parse(["--eggs", "--nap", "-EggColumn", "1"]) == nil)
        precondition(WindowTestMode.parse(["--eggs", "--nap", "-EggRow", "6"]) == nil)
        precondition(WindowTestMode.parse(["--eggs", "--moon", "-EggRow", "1"]) == nil)
        precondition(WindowTestMode.parse(["--paging", "--moon"]) == nil)
        precondition(WindowTestMode.parse(["-psn_0_12", "--folders", "--icon-reuse"]) == .folders)
        print("Window test mode checks passed")
    }
}
