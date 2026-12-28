import Foundation

// Validate before NSApplication.shared creates windows or registers input monitors.
enum WindowTestMode: String, CaseIterable {
    case startup = "--startup", desktopMenu = "--desktop-menu", fullscreenMenu = "--fullscreen-menu"
    case installScan = "--install-scan", customApps = "--custom-apps", settings = "--settings"
    case groupLaunch = "--group-launch", menuCover = "--menu-cover", panelRefresh = "--panel-refresh"
    case recovery = "--layout-recovery", prompts = "--prompts", hiddenApps = "--hidden-apps"
    case appActions = "--app-actions", folders = "--folders", folderMotion = "--folder-motion"
    case dockPaging = "--dock-paging", eggs = "--eggs", festivals = "--festivals"
    case gestures = "--gestures", paging = "--paging", memory = "--memory", idle = "--idle"
    case stress = "--stress", all = "--all"

    static let selected: WindowTestMode = {
        guard let mode = parse(Array(CommandLine.arguments.dropFirst())) else {
            let choices = allCases.map(\.rawValue).joined(separator: ", ")
            fputs("Invalid OldPadQA arguments. Choose one test with compatible options from \(choices).\n", stderr)
            exit(64)
        }
        return mode
    }()

    static func parse(_ arguments: [String]) -> Self? {
        var args = arguments.makeIterator()
        var modes = [Self]()
        var flags = Set<String>()
        var row: Int?, column: Int?
        while let arg = args.next() {
            if let mode = Self(rawValue: arg) { modes.append(mode) }
            else if arg.hasPrefix("--") { flags.insert(arg) }
            else if arg.hasPrefix("-psn_") { continue }
            else {
                // Cocoa -Key Value overrides such as -LastPage 0.
                guard arg.hasPrefix("-"), let value = args.next(), !value.hasPrefix("--") else { return nil }
                if arg == "-EggRow" {
                    guard row == nil, let n = Int(value), (1...5).contains(n) else { return nil }
                    row = n
                } else if arg == "-EggColumn" {
                    guard column == nil, let n = Int(value), (1...7).contains(n) else { return nil }
                    column = n
                }
            }
        }
        guard modes.count == 1, let mode = modes.first,
              !flags.isSuperset(of: ["--internal", "--external"]),
              !flags.isSuperset(of: ["--force-ca", "--require-metal"]) else { return nil }

        if row != nil || column != nil {
            guard mode == .eggs, row != nil, !flags.isDisjoint(with: ["--nap", "--kitten"]) else { return nil }
        }
        var allowed: Set<String> = ["--internal", "--external", "--capture", "--no-capture",
                                    "--trace-metal", "--force-ca", "--check-textures"]
        switch mode {
        case .eggs:
            guard !flags.isSuperset(of: ["--nap", "--kitten"]) else { return nil }
            allowed.formUnion(["--nap", "--kitten", "--moon"])
        case .startup:
            let silent = ["--background", "--after-update", "--recovery"]
            guard flags.intersection(silent).count <= 1 else { return nil }
            allowed.formUnion(silent + ["--expect-silent"])
        case .folders:
            allowed.insert("--icon-reuse")
        case .gestures:
            allowed.insert("--require-metal")
        case .paging:
            if flags.contains("--settle-refresh") {
                allowed.formUnion(["--settle-refresh", "--compare-indicator"])
            } else {
                allowed.formUnion(["--require-metal", "--manual-replay", "--check-handoff", "--pointer-replay"])
            }
        default: break
        }
        return flags.isSubset(of: allowed) ? mode : nil
    }
}
