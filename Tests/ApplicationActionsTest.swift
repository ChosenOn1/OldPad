import AppKit
import CoreServices

@main
struct ApplicationActionsTest {
    @MainActor
    static func main() throws {
        let launch = ApplicationActions.launchConfiguration()
        precondition(!launch.allowsRunningApplicationSubstitution && !launch.createsNewApplicationInstance)
        // A private temporary install root. No Finder requests, Trash operations
        // or prompts are sent by this test.
        let files = FileManager.default
        let base = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: base) }
        let root = base.appendingPathComponent("Applications")

        func fixture(_ path: String, id: String = "local.test.actions") throws -> AppEntry {
            let url = base.appendingPathComponent(path, isDirectory: true)
            let contents = url.appendingPathComponent("Contents")
            try files.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist = ["CFBundleIdentifier": id, "CFBundleExecutable": "Dummy", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            return AppEntry(url: url, name: "Example", bundleID: id)
        }

        let app = try fixture("Applications/Tools/带 空格 \".app")
        // Build the same event as Release, without sending it. No string
        // interpolation or Finder selection can change the chosen target.
        let event = FinderTrash.event(for: app.url)
        let address = event.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr))
        let item = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
        precondition(event.eventClass == kAECoreSuite && event.eventID == kAEDelete)
        precondition(address?.descriptorType == typeApplicationBundleID && address?.data == Data("com.apple.finder".utf8))
        precondition(event.numberOfItems == 1 && item?.descriptorType == typeFileURL && item?.fileURLValue == app.url)
        precondition(!ApplicationActions.canUninstall(app)) // outside the real installation roots
        var moved = [URL]()
        var failures = [ApplicationActions.Blocked]()
        var running = false
        @MainActor
        func request(_ entry: AppEntry, approve: ((ApplicationActions.Removal) -> Void)? = nil) -> ((Bool) -> Void)? {
            var decision: ((Bool) -> Void)?
            ApplicationActions.requestUninstall(entry, roots: [root], running: { running }, confirm: { title, detail, reply in
                precondition(title.contains(entry.name) && title.contains(entry.originalName))
                precondition(detail.contains("废纸篓") && detail.contains("保留"))
                precondition(decision == nil)
                decision = reply
            }, onBlocked: { failures.append($0) }, onApproved: approve ?? { moved.append($0.url) })
            return decision
        }
        @MainActor
        func expectBlocked(_ entry: AppEntry, _ reason: ApplicationActions.Blocked) {
            precondition(request(entry) == nil && failures == [reason] && moved.isEmpty)
            failures.removeAll()
        }
        let blocked = try [
            AppEntry(url: app.url, name: "Custom", bundleID: app.bundleID, isCustom: true),
            fixture("ApplicationsElsewhere/Test.app"),
            fixture("System/Applications/Test.app"),
            fixture("Applications/Test.bundle"),
            fixture("Applications/Container.app/Nested.app"),
            fixture("Applications/Self.app", id: Bundle.main.bundleIdentifier ?? "local.lightpad.launcher"),
            AppEntry(url: app.url, name: "Stale", bundleID: "different.app")
        ]
        for entry in blocked { expectBlocked(entry, .changed) }
        let link = root.appendingPathComponent("Alias.app")
        try files.createSymbolicLink(at: link, withDestinationURL: app.url)
        expectBlocked(AppEntry(url: link, name: "Alias", bundleID: app.bundleID), .changed)
        let linkedFolder = root.appendingPathComponent("Linked")
        try files.createSymbolicLink(at: linkedFolder, withDestinationURL: app.url.deletingLastPathComponent())
        let child = linkedFolder.appendingPathComponent(app.url.lastPathComponent)
        expectBlocked(AppEntry(url: child, name: "Other", bundleID: app.bundleID), .changed)
        running = true
        expectBlocked(app, .running)
        running = false

        // All decisions below arrive after requestUninstall has returned.
        let cancel = request(app)!
        cancel(false)
        cancel(true)
        precondition(moved.isEmpty && failures.isEmpty)

        let started = request(app)!
        running = true
        started(true)
        running = false
        started(true)
        precondition(moved.isEmpty && failures == [.running])
        failures.removeAll()

        let replacement = try fixture("Applications/Replacement.app")
        let replaced = request(app)!
        try files.moveItem(at: app.url, to: base.appendingPathComponent("Old.app"))
        try files.moveItem(at: replacement.url, to: app.url)
        replaced(true)
        precondition(moved.isEmpty && failures == [.changed])
        failures.removeAll()

        let accept = request(app.decorated(alias: .init("测试别名"), isHidden: false))!
        precondition(moved.isEmpty && failures.isEmpty)
        accept(true)
        accept(true)
        precondition(failures.isEmpty)
        precondition(moved == [app.url] && files.fileExists(atPath: app.url.path))

        // Deliver the two replies independently. No move reply means the
        // authorization path must have stopped before contacting Finder.
        @MainActor
        func simulate(permission: OSStatus = noErr, move: OSStatus? = nil,
                      duringAuthorization: () throws -> Void = {},
                      duringMove: () throws -> Void = {}) throws -> FinderTrash.Outcome {
            var approved: ApplicationActions.Removal?
            request(app, approve: { approved = $0 })!(true)
            var authorize: FinderTrash.Reply?
            var reply: FinderTrash.Reply?
            var outcomes = [FinderTrash.Outcome]()
            FinderTrash.testAuthorize = { callback in
                precondition(authorize == nil)
                authorize = callback
            }
            FinderTrash.testMove = { url, callback in
                precondition(url == app.url && reply == nil)
                reply = callback
            }
            let operation = FinderTrash(approved!) { outcomes.append($0) }
            defer { withExtendedLifetime(operation) {} }
            operation.start()
            operation.start()
            precondition(reply == nil && outcomes.isEmpty)
            try duringAuthorization()
            authorize!(permission)
            authorize!(noErr) // Duplicate or late consent must never send again.
            if let move {
                precondition(outcomes.isEmpty)
                try duringMove()
                reply!(move)
                reply!(noErr)
            } else {
                precondition(reply == nil)
            }
            precondition(outcomes.count == 1)
            return outcomes[0]
        }

        func expectFailure(_ outcome: FinderTrash.Outcome, _ detail: String) {
            guard case .failed(let message) = outcome, message.contains(detail) else {
                preconditionFailure("Expected \(detail), got \(outcome)")
            }
        }
        expectFailure(try simulate(permission: OSStatus(errAEEventNotPermitted)), "自动化")
        expectFailure(try simulate(permission: OSStatus(errAETimeout)), "超时")
        let cancelledPermission = try simulate(permission: OSStatus(userCanceledErr))
        precondition(cancelledPermission == .cancelled)
        expectFailure(try simulate(duringAuthorization: { running = true }), "退出")
        running = false
        let newApp = try fixture("Applications/New.app")
        expectFailure(try simulate(duringAuthorization: {
            try files.moveItem(at: app.url, to: base.appendingPathComponent("Previous.app"))
            try files.moveItem(at: newApp.url, to: app.url)
        }), "变化")
        let cancelledMove = try simulate(move: OSStatus(userCanceledErr))
        precondition(cancelledMove == .cancelled)
        expectFailure(try simulate(move: OSStatus(errAETimeout)), "检查")
        expectFailure(try simulate(move: OSStatus(errAEWaitCanceled)), "检查")
        expectFailure(try simulate(move: noErr), "无法确认")
        let destination = base.appendingPathComponent("Moved.app")
        let success = try simulate(move: noErr, duringMove: {
            try files.moveItem(at: app.url, to: destination)
        })
        precondition(success == .moved && files.fileExists(atPath: destination.path))
        print("Application action checks passed")
    }
}
