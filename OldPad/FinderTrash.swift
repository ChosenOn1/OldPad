import AppKit
import CoreServices

/// A single confirmed uninstall. Finder's "delete" command moves one item to
/// the Trash. Never use the current Finder selection, a shell or a script.
@MainActor
final class FinderTrash {
    enum Outcome: Equatable { case moved, cancelled, failed(String) }
    typealias Reply = (OSStatus) -> Void
    private enum Phase { case idle, authorizing, moving, finished }
    private var phase = Phase.idle
    private let removal: ApplicationActions.Removal
    private let completion: (Outcome) -> Void

    init(_ removal: ApplicationActions.Removal, completion: @escaping (Outcome) -> Void) {
        self.removal = removal
        self.completion = completion
    }

    func start() {
        guard phase == .idle else { return }
        phase = .authorizing
        // The consent API can block indefinitely. An expired approval must
        // never submit an event, even when the system prompt returns later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            self?.authorizationFinished(OSStatus(errAETimeout))
        }
        #if OLDPAD_QA
        Self.testAuthorize { [weak self] in self?.authorizationFinished($0) }
        #else
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            let status = AEDeterminePermissionToAutomateTarget(target.aeDesc,
                AEEventClass(kAECoreSuite), AEEventID(kAEDelete), true)
            DispatchQueue.main.async { [weak self] in self?.authorizationFinished(status) }
        }
        #endif
    }

    private func authorizationFinished(_ status: OSStatus) {
        guard phase == .authorizing else { return }
        guard status == noErr else { return finish(error(status)) }
        if let message = removal.problem() { return finish(.failed(message)) }
        phase = .moving
        let url = removal.url
        #if OLDPAD_QA
        Self.testMove(url) { [weak self] in self?.moveFinished($0) }
        #else
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.send(url)
            DispatchQueue.main.async { [weak self] in self?.moveFinished(result) }
        }
        #endif
    }

    private func moveFinished(_ status: OSStatus) {
        guard phase == .moving else { return }
        guard status == noErr else { return finish(error(status)) }
        // A successful transport alone doesn't prove the item moved.
        var info = stat()
        guard lstat(removal.url.path, &info) == -1, errno == ENOENT else {
            return finish(.failed("无法确认“\(removal.name)”已移到废纸篓，请在访达中检查。"))
        }
        finish(.moved)
    }

    private func finish(_ outcome: Outcome) {
        phase = .finished
        completion(outcome)
    }

    private func error(_ status: OSStatus) -> Outcome {
        switch Int(status) {
        case userCanceledErr: return .cancelled
        case errAEEventNotPermitted, errAEEventWouldRequireUserConsent, errAETargetAddressNotPermitted:
            return .failed("未获准控制访达。请在“系统设置 → 隐私与安全性 → 自动化”中允许 OldPad 控制访达。")
        case procNotFound: return .failed("访达未运行，请先打开访达。")
        case errAETimeout:
            return phase == .authorizing ? .failed("等待访达授权超时，已取消卸载。")
                : .failed("访达未及时回复，请先检查“\(removal.name)”是否已移到废纸篓。")
        case errAEWaitCanceled where phase == .moving:
            return .failed("已停止等待访达回复，请先检查“\(removal.name)”是否已移到废纸篓。")
        default:
            return .failed("访达无法将“\(removal.name)”移到废纸篓（错误 \(status)）。请在访达中检查。")
        }
    }

    #if OLDPAD_QA
    // Never request Automation access or send Apple events during UI tests.
    static var testAuthorize: (@escaping Reply) -> Void = { $0(OSStatus(errAEEventNotPermitted)) }
    static var testMove: (URL, @escaping Reply) -> Void = { _, reply in reply(OSStatus(userCanceledErr)) }
    #else
    private nonisolated static func send(_ url: URL) -> OSStatus {
        do {
            // Do not prompt again if consent was revoked after preflight.
            let noPrompt = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
            let reply = try event(for: url).sendEvent(
                options: [.waitForReply, .alwaysInteract, .canSwitchLayer, noPrompt], timeout: 90)
            return reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? noErr
        } catch {
            return OSStatus(clamping: (error as NSError).code)
        }
    }
    #endif

    nonisolated static func event(for url: URL) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite),
            eventID: AEEventID(kAEDelete), targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder"),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(fileURL: url), forKeyword: AEKeyword(keyDirectObject))
        return event
    }
}
