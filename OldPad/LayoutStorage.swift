import Foundation

/// The keys used by pre-guard releases remain read-only. In particular, running
/// one of those builds cannot erase a newer layout or its migration snapshot.
final class LayoutStorage {
    static let schema = 3
    // Keep the guarded preferences key so an older build sees the version gate.
    static let key = "OldPad.Collections.v2"
    static let legacy = "LightPad.Collections.v1"
    static let migration = "OldPad.Layout.beforeMigration"
    static let previous = "OldPad.Layout.previous"
    static let damaged = "OldPad.Layout.beforeRecovery"
    static let highestBuild = "OldPad.highestAppBuild"

    struct Block {
        let title: String
        let message: String
    }

    // Only advance the high-water mark once both gates have passed. Never
    // confuse a missing build stamp with one we can no longer interpret.
    static func admit(_ defaults: UserDefaults, build: Int) -> Block? {
        let stored = defaults.object(forKey: highestBuild)
        let highest = integer(stored)
        guard build > 0, stored == nil || (highest ?? 0) > 0 else {
            return Block(title: "无法确认 OldPad 版本", message: "版本记录异常。为保护布局，请使用最新版本的 OldPad。")
        }
        if let highest, highest > build {
            return Block(title: "无法使用旧版本的 OldPad",
                         message: "此 Mac 已使用过构建 \(highest)，当前为构建 \(build)。降级可能导致功能异常或布局丢失。请使用构建 \(highest) 或更高版本。")
        }
        if let data = primary(defaults) as? Data, isNewer(data) {
            return Block(title: "此布局需要更新版本的 OldPad",
                         message: "当前版本无法安全读取此布局，继续使用可能导致功能异常或配置丢失。请使用更高版本的 OldPad。")
        }
        if highest != build {
            defaults.set(build, forKey: highestBuild)
            guard integer(defaults.object(forKey: highestBuild)) == build else {
                return Block(title: "无法保存版本记录", message: "请检查本机存储空间和写入权限后重新打开 OldPad。")
            }
        }
        return nil
    }

    static func integer(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return Int(n.stringValue)
    }

    private static func value(_ defaults: UserDefaults, _ key: String) -> NSObject? {
        if let data = defaults.data(forKey: key) { return data as NSData }
        return defaults.object(forKey: key) as? NSObject
    }

    static func isNewer(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = root["schemaVersion"] as? NSNumber else { return false }
        return version.compare(NSNumber(value: schema)) == .orderedDescending
    }

    private static func primary(_ defaults: UserDefaults) -> NSObject? {
        value(defaults, key) ?? value(defaults, legacy)
    }

    enum Recovery {
        case partial, backup, empty, conflict

        var message: String {
            switch self {
            case .partial: return "已临时载入可恢复的布局，原件已保留。请在「…」中确认保存。"
            case .backup: return "当前布局无法读取，已临时载入备份。请在「…」中确认保存。"
            case .empty: return "无法读取布局，正使用临时布局。原件已保留，请在「…」中确认保存。"
            case .conflict: return "布局已变化或保存失败，当前修改仅在本次运行中有效。请重新打开 OldPad。"
            }
        }
    }

    private let defaults: UserDefaults
    private var expected: NSObject?
    private let legacySnapshot: NSObject?
    private let build: NSObject?
    private(set) var migrating: Bool
    var recovery: Recovery?
    var onFailure: ((String) -> Void)?

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        build = Self.value(defaults, Self.highestBuild)
        expected = Self.value(defaults, Self.key)
        legacySnapshot = expected == nil ? Self.value(defaults, Self.legacy) : nil
        migrating = legacySnapshot != nil
    }

    var original: NSObject? { migrating ? legacySnapshot : expected }

    var backups: [Data] {
        [Self.previous, Self.migration].compactMap { defaults.data(forKey: $0) }
    }

    private func store(_ object: NSObject, as key: String) -> Bool {
        defaults.set(object, forKey: key)
        return Self.value(defaults, key) == object
    }

    @discardableResult
    func write(_ data: Data, confirmed: Bool = false) -> Bool {
        guard recovery == nil || (confirmed && recovery != .conflict) else { return false }
        guard Self.value(defaults, Self.key) == expected,
              expected != nil || Self.value(defaults, Self.legacy) == legacySnapshot,
              Self.value(defaults, Self.highestBuild) == build else { return failed() }
        // Back up the bytes actually read, including any fields we don't know.
        // Never rotate an unreadable record over a good recovery candidate.
        if confirmed {
            if let original, !store(original, as: Self.damaged) { return failed() }
        } else if migrating {
            guard let original, store(original, as: Self.migration) else { return failed() }
        } else if let expected, !store(expected, as: Self.previous) {
            return failed()
        }
        guard store(data as NSData, as: Self.key) else { return failed() }
        expected = data as NSData
        migrating = false
        recovery = nil
        return true
    }

    private func failed() -> Bool {
        recovery = .conflict
        onFailure?(Recovery.conflict.message)
        return false
    }
}
