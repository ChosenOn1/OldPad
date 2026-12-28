import Foundation

@main
struct GroupLauncherTest {
    @MainActor static func main() {
        let launcher = GroupLauncher()
        let apps = (0..<40).map { i in
            AppEntry(url: URL(fileURLWithPath: "/tmp/GroupLaunch\(i).app"), name: "App\(i)",
                     bundleID: i == 1 ? "test.0" : "test.\(i)", layoutID: "slot.\(i)")
        }
        let twin = apps[0].placed(at: IconID(apps[0].appID, token: UUID()))
        let hidden = apps[3].decorated(alias: nil, isHidden: true)
        let samePath = AppEntry(url: apps[2].url, name: "Duplicate", bundleID: "duplicate")
        var running = Set([apps[0].url])
        var missing = Set([apps[4].appID])
        launcher.runningURLs = { running }
        launcher.available = { !missing.contains($0.appID) }
        let plan = launcher.plan([apps[0], twin, apps[1], apps[2], hidden, apps[4], samePath])
        precondition(plan.apps.map(\.appID) == [apps[1].appID, apps[2].appID])
        precondition(plan.running == 1 && plan.missing == 1 && !plan.requiresConfirmation)
        precondition(launcher.plan(Array(apps.prefix(7))).requiresConfirmation)
        precondition(!launcher.plan(Array(apps.prefix(6))).requiresConfirmation)
        precondition(launcher.plan(apps).apps.last?.appID == apps.last?.appID)
        running.removeAll()
        missing.removeAll()

        var ticks = [() -> Void](), timeouts = [() -> Void]()
        var replies = [(Bool) -> Void](), sent = [AppID](), activates = [Bool]()
        var results = [[AppID]]()
        launcher.schedule = { delay, work in
            if delay == 0.3 { ticks.append(work) }
            else { precondition(delay == 30); timeouts.append(work) }
        }
        launcher.open = { app, activate, reply in
            sent.append(app.appID)
            activates.append(activate)
            replies.append(reply)
        }
        func start(_ targets: [AppEntry]) {
            launcher.start(launcher.plan(targets)) { results.append($0.map(\.appID)) }
        }
        start([twin, apps[1], apps[2], apps[3], apps[4]])
        precondition(launcher.plan([apps[0], apps[1]]).pending == 2)
        precondition(sent == [twin.appID] && activates == [true])
        running.insert(apps[1].url)
        missing.insert(apps[3].appID)
        while !ticks.isEmpty { ticks.removeFirst()() }
        precondition(sent == [twin.appID, apps[2].appID, apps[4].appID])
        precondition(activates == [true, false, false])
        replies[2](false)
        replies[2](true)
        replies[1](true)
        precondition(results.isEmpty)
        timeouts[0]()
        precondition(results == [[twin.appID, apps[3].appID, apps[4].appID]])
        start([apps[0]])
        replies[0](true)
        timeouts[0]()
        precondition(launcher.plan([twin]).pending == 1 && results.count == 1)
        replies[3](true)
        for timeout in timeouts { timeout() }
        precondition(results.count == 2 && results[1].isEmpty)
        start([apps[0], apps[2]])
        launcher.cancelAll()
        ticks.removeFirst()()
        replies.last?(false)
        precondition(results.count == 2 && sent.count == 5 && launcher.plan([twin]).pending == 0)
        checkValidationOrder(next: apps[1])
        print("GroupLauncherTest passed")
    }

    @MainActor private static func checkValidationOrder(next: AppEntry) {
        let slow = AppEntry(url: URL(fileURLWithPath: "/Volumes/Test/Slow.app"), name: "Slow",
                            bundleID: "test.slow", version: "1", isCustom: true)
        enum Scenario: CaseIterable { case slowSuccess, invalid, running, removed, timedOut, cancelled }
        for scenario in Scenario.allCases {
            let launcher = GroupLauncher()
            var ticks = [() -> Void](), checks = [() -> Void](), timeouts = [() -> Void]()
            var validation: ((Bool) -> Void)?
            var sent = [AppID](), activated = [Bool](), replies = [(Bool) -> Void]()
            var results = [[AppID]]()
            launcher.schedule = { delay, work in
                switch delay {
                case 0.3: ticks.append(work)
                case 5: checks.append(work)
                case 30: timeouts.append(work)
                default: preconditionFailure("unexpected timer")
                }
            }
            launcher.validation = { app, reply in
                if app.isCustom { validation = reply }
                else { reply(true) }
            }
            launcher.open = { app, activate, reply in
                sent.append(app.appID)
                activated.append(activate)
                replies.append(reply)
            }
            let apps = [slow, next]
            launcher.start(launcher.plan(apps)) { results.append($0.map(\.appID)) }
            precondition(ticks.isEmpty && sent.isEmpty && validation != nil && checks.count == 1)
            precondition(launcher.plan(apps).pending == 2)
            switch scenario {
            case .running: launcher.runningURLs = { [slow.url] }
            case .removed: launcher.isCurrent = { $0.appID != slow.appID }
            case .timedOut: checks[0]()
            case .cancelled: launcher.cancelAll()
            case .slowSuccess, .invalid: break
            }
            validation?(scenario != .invalid)
            validation?(true)
            checks[0]()
            if scenario == .cancelled {
                precondition(sent.isEmpty && ticks.isEmpty && results.isEmpty && launcher.plan(apps).pending == 0)
                continue
            }
            let launchedSlow = scenario == .slowSuccess
            precondition(ticks.count == 1 && sent == (launchedSlow ? [slow.appID] : []))
            ticks.removeFirst()()
            precondition(sent == (launchedSlow ? [slow.appID, next.appID] : [next.appID]))
            precondition(activated == (launchedSlow ? [true, false] : [true]) && results.isEmpty)
            for reply in replies.reversed() { reply(true) }
            for timeout in timeouts { timeout() }
            let failed = scenario == .invalid || scenario == .timedOut
            precondition(results == [failed ? [slow.appID] : []])
        }
    }
}
