import AppKit
import Carbon.HIToolbox

private final class RelaunchDefaults: UserDefaults {
    var values = [String: Any]()
    var readOnly = false
    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) {
        if !readOnly { values.removeValue(forKey: key) }
    }
}

@main
enum LaunchPolicyTest {
    private static func event(_ id: AEEventID = kAEOpenApplication, reason: OSType? = nil,
                              restore: OSType? = nil) -> NSAppleEventDescriptor {
        let result = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: id,
                                            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                            transactionID: AETransactionID(kAnyTransactionID))
        if let reason {
            result.setParam(NSAppleEventDescriptor(enumCode: reason), forKeyword: keyAEPropData)
        }
        if let restore {
            result.setParam(NSAppleEventDescriptor(enumCode: restore), forKeyword: keyAERestoreAppState)
        }
        return result
    }

    @MainActor
    static func main() async {
        func shows(_ arguments: [String] = [], isDefault: Bool? = true,
                   event: NSAppleEventDescriptor? = nil) -> Bool {
            var info = [AnyHashable: Any]()
            if let isDefault { info[NSApplication.launchIsDefaultUserInfoKey] = NSNumber(value: isDefault) }
            let notification = Notification(name: NSApplication.didFinishLaunchingNotification, userInfo: info)
            return LaunchPolicy.shouldShowPanel(onLaunch: notification, arguments: ["OldPad"] + arguments, event: event)
        }

        precondition(shows(event: event()), "first and later manual opens")
        precondition(shows(isDefault: nil), "manual launch without launch metadata")
        precondition(shows(["-DisablePinch", "YES"], event: event(restore: kAENo)))
        precondition(!shows(isDefault: false), "AppKit non-default launch")
        precondition(!shows(event: event(reason: keyAELaunchedAsLogInItem)))
        precondition(!shows(event: event(reason: keyAELaunchedAsServiceItem)))
        precondition(!shows(event: event(restore: kAEYes)))
        for argument in ["--background", "--after-update", "--recovery"] {
            precondition(!shows(["-DisablePinch", "YES", argument], event: event()))
            precondition(!LaunchPolicy.isBackgroundEvent(event(kAEReopenApplication)))
            precondition(shows(), "a silent launch must not consume the next manual launch")
        }
        precondition(LaunchPolicy.isBackgroundEvent(event(kAEReopenApplication, restore: kAEYes)))
        precondition(LaunchPolicy.isBackgroundEvent(event(kAEReopenApplication, reason: keyAELaunchedAsLogInItem)))
        precondition(!LaunchPolicy.isBackgroundEvent(nil))
        print("Manual launch, login, service, restoration, update, recovery and reopen checks passed")
        checkUpdateRelaunch()
        await checkBlockedLaunch(visible: CommandLine.arguments.contains("--show-launch-block"))
    }

    private static func checkUpdateRelaunch() {
        let prefs = RelaunchDefaults()
        let date = Date()
        func record() {
            UpdateRelaunch.record(build: "13", defaults: prefs, path: "/Test/OldPad.app", now: date)
        }
        func consume(_ build: String? = "13", path: String = "/Test/OldPad.app",
                     age: TimeInterval = 1) -> Bool {
            UpdateRelaunch.consume(defaults: prefs, build: build, path: path, now: date.addingTimeInterval(age))
        }

        precondition(!consume(), "a version change alone must not suppress manual launch")
        record()
        precondition(consume() && !consume(), "silent once on the expected build and path")
        for build in ["12", "14", nil] {
            record()
            precondition(!consume(build) && !consume(), "retire even on a failed update")
        }
        record()
        precondition(!consume(path: "/Copy/OldPad.app") && !consume())
        for age in [-1.0, 30, 3600] {
            record()
            precondition(!consume(age: age) && !consume())
        }
        record()
        prefs.readOnly = true
        precondition(!consume(), "a request that cannot be consumed must not suppress launch")
        print("Update relaunch, one-shot consumption, failed installation, path and expiry checks passed")
    }

    @MainActor
    private static func checkBlockedLaunch(visible: Bool) async {
        let app = NSApplication.shared
        if visible {
            guard !NSScreen.screens.isEmpty else {
                print("No display for --show-launch-block")
                exit(2)
            }
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
        }
        for action in ["button", "close", "escape", "return", "w", "q"] {
            var exits = 0
            let block = LaunchBlockWindow(title: "无法使用旧版本的 OldPad",
                message: "此设备曾运行过更高版本的 OldPad。降级可能导致部分功能异常。\n\n已使用版本 2.0.0\n当前版本 1.0.0") { exits += 1 }
            if visible && action == "button" {
                block.show()
                block.show()
                for _ in 0..<50 where !block.isKeyWindow || !block.isOnActiveSpace {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                precondition(block.isVisible && block.isOnActiveSpace)
                precondition(block.isKeyWindow)
                precondition(app.windows.filter { $0 is LaunchBlockWindow && $0.isVisible }.count == 1)
                block.orderOut(nil)
                precondition(exits == 0)
                block.show()
                precondition(block.isVisible && block.screen?.visibleFrame.contains(block.frame) == true)
            }
            precondition(block.canBecomeKey && !block.hidesOnDeactivate && app.modalWindow == nil)
            let stack = block.contentView as! NSStackView
            stack.layoutSubtreeIfNeeded()
            let buttons = stack.arrangedSubviews.compactMap { $0 as? NSButton }
            precondition(buttons.count == 1 && buttons[0].title == "退出 OldPad")
            precondition(stack.arrangedSubviews.allSatisfy { !$0.frame.isEmpty && stack.bounds.contains($0.frame) })
            switch action {
            case "button": buttons[0].performClick(nil)
            case "close": block.performClose(nil)
            case "escape": block.cancelOperation(nil)
            default:
                let key = action == "return" ? "\r" : action
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: key == "\r" ? [] : .command,
                                            timestamp: 0, windowNumber: block.windowNumber, context: nil,
                                            characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                                            keyCode: key == "\r" ? 36 : (key == "q" ? 12 : 13))!
                precondition(block.performKeyEquivalent(with: event))
            }
            precondition(exits == 1 && !block.isVisible, action)
            block.close()
            block.show()
            precondition(exits == 1 && !block.isVisible)
        }
        print("Blocked launch window layout, exit routes and stale callbacks passed")
    }
}
