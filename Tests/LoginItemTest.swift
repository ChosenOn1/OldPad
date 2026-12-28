import ServiceManagement

private actor MockLoginService: LoginItemService {
    enum Result { case success, denied, failed }
    private var value: SMAppService.Status = .enabled
    private var result = Result.success
    private var pause = false
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var requests: [Bool] = []

    var status: SMAppService.Status {
        get async {
            let snapshot = value
            if pause {
                pause = false
                await withCheckedContinuation { continuation = $0 }
            }
            return snapshot
        }
    }

    func prepare(_ status: SMAppService.Status, _ outcome: Result = .success, pause: Bool = false) {
        value = status
        result = outcome
        self.pause = pause
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }

    func setEnabled(_ enabled: Bool) throws {
        requests.append(enabled)
        switch result {
        case .success: value = enabled ? .enabled : .notRegistered
        case .denied: value = .requiresApproval
        case .failed: throw CocoaError(.fileWriteNoPermission)
        }
    }
}

@main @MainActor
struct LoginItemTest {
    static func main() async {
        let service = MockLoginService()
        let item = LoginItem(service: service, noticeDelay: .milliseconds(40))
        var active = true
        var jumps = 0
        item.canChange = { active }
        item.openSettings = { jumps += 1 }
        func wait(for condition: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(3)
            while !condition() {
                precondition(ContinuousClock.now < deadline)
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        func check(_ status: SMAppService.Status, _ expected: [Bool], notice: Bool = false) async {
            await wait { !item.busy }
            let requests = await service.requests
            precondition(requests == expected && item.status == status)
            precondition((item.notice != nil) == notice)
        }

        // An existing entry must survive initialization and focus changes.
        precondition(item.status == nil && !item.editable)
        item.refresh()
        item.refresh()
        await check(.enabled, [])
        item.setEnabled(true)
        active = false
        item.setEnabled(false)
        active = true
        await check(.enabled, [])

        item.setEnabled(false)
        item.setEnabled(false)
        await check(.notRegistered, [false])
        item.setEnabled(true)
        await check(.enabled, [false, true])
        await service.prepare(.enabled, .failed)
        item.setEnabled(false)
        await check(.enabled, [false, true, false], notice: true)

        // A stale switch must never write after a manual system change.
        await service.prepare(.notRegistered, .denied)
        item.setEnabled(false)
        await check(.notRegistered, [false, true, false])
        item.setEnabled(true)
        let requests = [false, true, false, true]
        await check(.requiresApproval, requests, notice: true)
        precondition(!item.editable && !item.enabled && jumps == 0)
        item.setEnabled(true)
        active = false
        item.showSettings()
        precondition(jumps == 0)
        active = true
        item.showSettings()
        precondition(jumps == 1)
        item.refresh()
        await check(.requiresApproval, requests, notice: true)
        await service.prepare(.enabled)
        item.refresh()
        await check(.enabled, requests)
        item.showSettings()
        precondition(jumps == 1)

        // A slow preflight must not commit after close and reopen.
        await service.prepare(.enabled, pause: true)
        item.setEnabled(false)
        await wait { item.notice != nil }
        precondition(item.busy && !item.editable)
        active = false
        await service.prepare(.notFound)
        active = true
        item.refresh()
        await service.resume()
        await check(.notFound, requests, notice: true)
        precondition(!item.editable)
        print("Login item tests passed")
    }
}
