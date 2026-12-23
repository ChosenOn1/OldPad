#if canImport(Sparkle)
import AppKit
import Combine
import Sparkle

private extension Error {
    var sparkleCode: SUError? {
        let error = self as NSError
        guard error.domain == SUSparkleErrorDomain, let code = Int32(exactly: error.code) else { return nil }
        return SUError(rawValue: code)
    }
}

// Sparkle owns scheduling, signature verification and installation. Its user
// driver only updates Settings. It never activates OldPad or opens a panel.
@MainActor
final class AppUpdater: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle, checking, downloading, extracting, ready, installing
        case available(version: String, notes: String)
        case result(String), failure(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var automatic = true
    @Published private(set) var preparingAutomatically = false
    @Published private(set) var progress: Double?
    @Published private(set) var canCheck = false
    @Published private(set) var backgroundVersion: String?
    private(set) var actionID = UUID()
    private var automaticCycle = false
    private var queuedBuild: String?
    private var updater: SPUUpdater?
    private var observation: NSKeyValueObservation?
    private var answer: ((SPUUserUpdateChoice) -> Void)?
    private var cancelRequest: (() -> Void)?
    private var deadline: Task<Void, Never>?
    private var expected: UInt64 = 0
    private var received: UInt64 = 0
    private var installingBuild: String?
    private var restartBuild: String?
    private var waitingForInstallerExit = false
    private enum QuitState { case idle, waiting, retrying }
    private var quitState = QuitState.idle
    var onInstallerLaunch: () -> Void = {}
    private(set) var launchingInstaller = false
    var canInteract: () -> Bool = { false }
    var canChangeAutomatic: () -> Bool = { false }
    var isConfigured: Bool { updater != nil }

    func start() {
        guard updater == nil else { return }
        let service = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do {
            service.sendsSystemProfile = false
            // Migrate the old "check automatically" preference. The separate
            // download/install preference is owned and persisted by Sparkle.
            if !service.automaticallyChecksForUpdates { service.automaticallyChecksForUpdates = true }
            try service.start()
            updater = service
            automatic = service.automaticallyDownloadsUpdates
            observation = service.observe(\.sessionInProgress, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshAvailability() }
            }
        } catch {
            transition(.failure("更新服务启动失败，请检查应用是否完整。"))
        }
    }

    private func refreshAvailability() {
        guard let updater else { return }
        canCheck = !waitingForInstallerExit && updater.canCheckForUpdates && !updater.sessionInProgress
    }

    // The failed helper can briefly keep its XPC endpoint after the updater
    // finishes the session. A new check would try to resume the failed install.
    private func allowInstallerCleanup() {
        guard !waitingForInstallerExit else { return }
        waitingForInstallerExit = true
        canCheck = false
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            self?.waitingForInstallerExit = false
            self?.refreshAvailability()
        }
    }

    func setAutomatic(_ enabled: Bool) {
        guard let updater, canChangeAutomatic(), phase != .installing else { return }
        updater.automaticallyDownloadsUpdates = enabled
        automatic = updater.automaticallyDownloadsUpdates
        if !automatic, preparingAutomatically, phase == .ready, let answer {
            cancelPreparedUpdate(answer)
        }
    }

    func check() {
        guard let updater, canCheck, canInteract(), updater.canCheckForUpdates, !updater.sessionInProgress else { return }
        canCheck = false
        transition(.checking)
        updater.checkForUpdates()
    }

    func choose(_ choice: SPUUserUpdateChoice, id: UUID) {
        guard id == actionID, canInteract(), let answer else { return }
        switch phase {
        case .available:
            switch choice {
            case .install: transition(.downloading)
            case .skip:
                backgroundVersion = nil
                transition(.result("已跳过此版本。仍可手动检查更新。"))
            default: transition(.idle)
            }
        case .ready:
            guard choice == .install || choice == .skip else { return }
            if choice == .skip {
                if preparingAutomatically { backgroundVersion = nil }
                cancelPreparedUpdate(answer)
                return
            }
            preparingAutomatically = false
            transition(.installing)
        default: return
        }
        answer(choice)
    }

    func cancel(id: UUID) {
        guard id == actionID else { return }
        leaveAbout()
    }

    // A late reply must not install anything after closing or switching pages.
    // At the ready stage Sparkle's .dismiss would still install on quit.
    func leaveAbout() {
        guard phase != .installing, !preparingAutomatically else { return }
        let cancel = cancelRequest
        let reply = answer
        let wasReady = phase == .ready
        if wasReady || phase == .extracting { allowInstallerCleanup() }
        transition(.idle)
        cancel?()
        reply?(wasReady ? .skip : .dismiss)
    }

    private func cancelPreparedUpdate(_ reply: (SPUUserUpdateChoice) -> Void) {
        allowInstallerCleanup()
        preparingAutomatically = false
        transition(.idle)
        reply(.skip)
    }

    private var cancelingInstallation: Bool {
        waitingForInstallerExit || (preparingAutomatically && !automatic && phase == .extracting)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Sparkle dispatches .skip and then cancels the installer over XPC.
        // If the host exits first, install-on-quit can still replace the app.
        guard cancelingInstallation, quitState != .retrying else { return .terminateNow }
        // .terminateLater spins an AppKit event loop that can prevent the
        // queued cancellation from running when quit came from the main queue.
        guard quitState == .idle else { return .terminateCancel }
        quitState = .waiting
        Task {
            // A stalled installer must never prevent quitting indefinitely.
            for _ in 0..<100 {
                guard cancelingInstallation else { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            quitState = .retrying
            sender.terminate(nil)
            quitState = .idle
        }
        return .terminateCancel
    }

    func applicationWillTerminate() {
        if let restartBuild { UpdateRelaunch.record(build: restartBuild) }
    }

    private func transition(_ next: Phase) {
        deadline?.cancel()
        deadline = nil
        actionID = UUID()
        answer = nil
        cancelRequest = nil
        progress = nil
        phase = next
    }

    private func timeout(after seconds: UInt64, message: String) {
        deadline?.cancel()
        let id = actionID
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            guard let self, actionID == id else { return }
            let cancel = cancelRequest
            transition(.failure(message))
            cancel?()
        }
    }
}

extension AppUpdater: SPUUserDriver, SPUUpdaterDelegate {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        automaticCycle = updateCheck == .updatesInBackground && updater.automaticallyDownloadsUpdates
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        // The update driver is selected before the network request. If the
        // switch changed while fetching the feed, stop before the ZIP request.
        if automaticCycle && !automatic {
            backgroundVersion = item.displayVersionString
            throw CancellationError()
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        backgroundVersion = item.displayVersionString
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        guard automaticCycle else { return }
        preparingAutomatically = true
        transition(.downloading)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock: @escaping () -> Void) -> Bool {
        // Leave install-on-quit with Sparkle. Its immediate block can only
        // install; resuming the staged update also gives us a cancellation path.
        queuedBuild = item.versionString
        return false
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        guard updateCheck == .updatesInBackground, queuedBuild != nil, error == nil else { return }
        updater.checkForUpdates()
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        if queuedBuild != nil {
            // The installer went away. Do not turn a resume into a new download.
            queuedBuild = nil
            preparingAutomatically = false
            transition(.idle)
        }
        guard phase == .checking else { cancellation(); return }
        cancelRequest = cancellation
        timeout(after: 30, message: "检查更新超时，请稍后重试。")
    }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if state.stage == .installing {
            let matches = queuedBuild == nil || queuedBuild == item.versionString
            queuedBuild = nil
            guard matches, automatic else {
                cancelPreparedUpdate(reply)
                return
            }
            preparingAutomatically = true
            transition(.ready)
            answer = reply
            return
        }
        // Scheduled checks, including automatic downloads that still require
        // authorization, only light the badge. A manual check resumes them.
        guard state.userInitiated && phase == .checking else {
            if preparingAutomatically {
                preparingAutomatically = false
                transition(.idle)
            }
            reply(.dismiss)
            return
        }
        guard !item.isInformationOnlyUpdate, item.fileURL != nil else {
            transition(.result("此版本需要从 GitHub Releases 手动下载。"))
            reply(.dismiss)
            return
        }
        let notes = item.itemDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        transition(.available(version: item.displayVersionString, notes: String(notes.prefix(4000))))
        answer = reply
    }

    // Our signed feeds carry inline, plain-text notes only.
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate updateItem: SUAppcastItem) -> Bool { false }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        if phase == .checking {
            let code = ((error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.intValue ?? -1
            let incompatible = code == SPUNoUpdateFoundReason.systemIsTooOld.rawValue ||
                code == SPUNoUpdateFoundReason.systemIsTooNew.rawValue ||
                code == SPUNoUpdateFoundReason.hardwareDoesNotSupportARM64.rawValue
            transition(.result(incompatible ? "暂无适用于此 Mac 的新版本。" : "已是最新版本。"))
        }
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        restartBuild = nil
        if phase == .extracting || phase == .installing { allowInstallerCleanup() }
        if phase != .idle {
            let message: String
            switch error.sparkleCode {
            case .signatureError, .validationError:
                message = "更新包验证失败，已停止安装。"
            case .downloadError where phase == .checking:
                message = "暂时无法从 GitHub 获取更新清单，请稍后重试。"
            case .downloadError:
                message = "下载更新失败，请检查网络后重试。"
            case .appcastParseError, .appcastError:
                message = "暂时无法获取有效的更新清单，请稍后重试。"
            default: message = "更新未完成。\(error.localizedDescription)"
            }
            transition(.failure(message))
        }
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        guard phase == .downloading else { cancellation(); return }
        received = 0
        expected = 0
        cancelRequest = cancellation
        timeout(after: 300, message: "下载超时，请重试。")
    }

    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) { expected = length }
    func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard phase == .downloading, expected > 0 else { return }
        received += min(length, expected - min(received, expected))
        progress = min(1, Double(received) / Double(expected))
    }

    func showDownloadDidStartExtractingUpdate() {
        guard phase == .downloading else { return }
        transition(.extracting)
    }

    func updater(_ updater: SPUUpdater, willExtractUpdate item: SUAppcastItem) {
        if preparingAutomatically {
            transition(.extracting)
            return
        }
        launchingInstaller = true
        onInstallerLaunch()
    }

    func updater(_ updater: SPUUpdater, didExtractUpdate item: SUAppcastItem) {
        launchingInstaller = false
    }

    func showExtractionReceivedProgress(_ fraction: Double) {
        guard phase == .extracting else { return }
        progress = min(max(fraction, 0), 1)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard phase == .extracting || phase == .downloading else { reply(.skip); return }
        transition(.ready)
        answer = reply
    }

    func showInstallingUpdate(withApplicationTerminated terminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        transition(.installing)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        transition(.result("更新已安装。"))
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        launchingInstaller = false
        switch phase {
        case .result, .failure: break
        default: transition(.idle)
        }
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        installingBuild = item.versionString
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        restartBuild = installingBuild
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        launchingInstaller = false
        queuedBuild = nil
        if preparingAutomatically {
            preparingAutomatically = false
            transition(.idle)
        }
        if error.sparkleCode == .noUpdateError {
            backgroundVersion = nil
        }
        installingBuild = nil
        restartBuild = nil
    }
}
#endif
