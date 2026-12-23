import AppKit
import Darwin

// Shared contact layout for the existing trackpad callback. Only the pinch
// recognizer needs positions. Dragging uses the cursor coordinates from macOS.
private enum ContactLayout {
    static let stride = 96
    static func state(_ contact: UnsafeRawPointer) -> Int32 {
        contact.loadUnaligned(fromByteOffset: 20, as: Int32.self)
    }

    static func hasThreeActive(_ buffer: UnsafeRawPointer?, count: Int32) -> Bool {
        guard let buffer, (3...16).contains(count) else { return false }
        var active = 0
        for i in 0..<Int(count) {
            switch state(buffer.advanced(by: i * stride)) {
            case 3, 4:
                active += 1
                if active > 3 { return false }
            case 0...7: continue
            default: return false
            }
        }
        return active == 3
    }
}

// Geometry is in trackpad-width units. Count only active contacts, since the
// driver can report lifting fingers in the same frame.
private struct PinchFrame {
    let center: SIMD2<Double>
    let radius: Double
    let activeCount: Int
    let fingers: UInt32

    init?(_ buffer: UnsafeRawPointer?, count: Int32) {
        guard let buffer, (4...16).contains(count) else { return nil }
        var sum = SIMD2<Double>.zero
        var squared = 0.0
        var ids: UInt32 = 0
        var n = 0
        // MultitouchSupport's 64-bit MTTouch ABI: 96 bytes per contact,
        // path ID at +16, state at +20, normalized position at +32 / +36.
        for i in 0..<Int(count) {
            let p = buffer.advanced(by: i * ContactLayout.stride)
            let state = ContactLayout.state(p)
            guard (0...7).contains(state) else { return nil }
            guard state == 3 || state == 4 else { continue } // make / touching
            n += 1
            guard n <= 5 else { return nil }
            let x = Double(p.loadUnaligned(fromByteOffset: 32, as: Float.self))
            let y = Double(p.loadUnaligned(fromByteOffset: 36, as: Float.self))
            guard (-0.1...1.1).contains(x), (-0.1...1.1).contains(y) else { return nil }
            let point = SIMD2(x, y * 0.65)
            sum += point
            squared += (point * point).sum()
            // Commutative fingerprint, independent of the driver's array order.
            let id = p.loadUnaligned(fromByteOffset: 16, as: UInt32.self)
            ids &+= (id &* id) &+ (id &* 65537)
        }
        guard n == 4 || n == 5 else { return nil }
        activeCount = n
        center = sum / Double(n)
        radius = sqrt(max(0, squared / Double(n) - (center * center).sum()))
        fingers = ids
    }
}

private struct PinchStroke {
    var initial: PinchFrame
    let wasVisible: Bool
    var progress: Double?
    var carriedProgress: Double?
    var rejected = false

    // A fifth contact changes both the centroid and radius even at rest.
    // Carry over any visible animation without treating that jump as motion.
    mutating func addFifthFinger(_ frame: PinchFrame) {
        initial = frame
        carriedProgress = progress
    }

    mutating func advance(_ frame: PinchFrame) -> CGFloat? {
        guard !rejected else { return nil }
        let offset = frame.center - initial.center
        let translation = sqrt((offset * offset).sum())
        let travel = (frame.radius - initial.radius) * (wasVisible ? 1 : -1)
        // A swipe moves the centroid without shrinking the hand.
        // Reject it before acquisition so lift-off jitter can't toggle the grid.
        if progress == nil {
            if translation > 0.04 && translation > 2 * abs(travel) {
                rejected = true
                return nil
            }
            guard travel > 0.012, travel * 2 > translation else { return nil }
        }
        let fullTravel = min(0.11, max(0.055, initial.radius * 0.42))
        let delta = (travel - (carriedProgress == nil ? 0.01 : 0)) / (fullTravel - 0.01)
        let fraction = min(1, max(0, (carriedProgress ?? 0) + delta))
        progress = fraction
        return CGFloat(wasVisible ? 1 - fraction : fraction)
    }

    var destination: Bool {
        (progress ?? 0) >= 0.36 ? !wasVisible : wasVisible
    }
}

// The public AppKit magnification event does not expose global contact geometry.
// Resolve the optional, undocumented framework at runtime. No system defaults
// are written and no events are consumed. Keep the library loaded for the
// process lifetime in case a driver callback finishes after unregistration.
private struct TouchAPI {
    typealias Device = UnsafeRawPointer
    typealias Callback = @convention(c) (Device?, UnsafeRawPointer?, Int32, Double, Int32) -> Void
    typealias Register = @convention(c) (Device, Callback) -> Void
    typealias Dimensions = @convention(c) (Device, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
    typealias Devices = @convention(c) () -> Unmanaged<CFArray>?
    typealias Start = @convention(c) (Device, Int32) -> Void
    typealias Stop = @convention(c) (Device) -> Void
    typealias Running = @convention(c) (Device) -> Bool
    let devices: Devices
    let register, unregister: Register
    let start: Start
    let stop: Stop
    let dimensions: Dimensions?
    let running: Running?
    static let shared = TouchAPI()

    private init?() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_LOCAL | RTLD_LAZY) else { return nil }
        func resolve<T>(_ name: String, _: T.Type) -> T? {
            guard let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: T.self)
        }
        guard let devices = resolve("MTDeviceCreateList", Devices.self),
              let register = resolve("MTRegisterContactFrameCallback", Register.self),
              let unregister = resolve("MTUnregisterContactFrameCallback", Register.self),
              let start = resolve("MTDeviceStart", Start.self),
              let stop = resolve("MTDeviceStop", Stop.self) else { return nil }
        self.devices = devices
        self.register = register
        self.unregister = unregister
        self.start = start
        self.stop = stop
        dimensions = resolve("MTDeviceGetSensorDimensions", Dimensions.self)
        running = resolve("MTDeviceIsRunning", Running.self)
    }
}

// One uninterrupted three-finger hold. Stationary fingers need not produce
// new samples, so only the initial pickup has a freshness requirement.
struct ThreeFingerContact: Equatable {
    let device: UInt
    let began: TimeInterval
    var lastSample = ProcessInfo.processInfo.systemUptime

    var isRecent: Bool { ProcessInfo.processInfo.systemUptime - lastSample < 0.12 }
}

// Callbacks run off the main thread. A keyed relay avoids passing an unretained
// Swift object through C. Ordinary one- and two-finger frames never reach AppKit.
private final class ContactRelay: @unchecked Sendable {
    typealias Receiver = @MainActor (UInt, PinchFrame?) -> Void
    static let shared = ContactRelay()
    private let lock = NSLock()
    private var receivers: [UInt: Receiver] = [:]
    private var tracking: Set<UInt> = []
    private var checkDrags = false
    private var lastThree: ThreeFingerContact?

    // System drag recognition may cancel the view's touch sequence before the
    // first mouse drag. Reuse active pinch callbacks only while the panel is up.
    func setDragDetection(_ enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        checkDrags = enabled
        lastThree = nil
    }

    var activeContact: ThreeFingerContact? {
        lock.lock()
        defer { lock.unlock() }
        return lastThree
    }

    func set(_ device: TouchAPI.Device, receiver: Receiver?) {
        let id = UInt(bitPattern: device)
        lock.lock()
        receivers[id] = receiver
        tracking.remove(id)
        if lastThree?.device == id { lastThree = nil }
        lock.unlock()
    }

    func receive(_ device: TouchAPI.Device, _ contacts: UnsafeRawPointer?, _ count: Int32) {
        let id = UInt(bitPattern: device)
        lock.lock()
        defer { lock.unlock() }
        guard let receiver = receivers[id] else { return }
        if checkDrags {
            if count >= 3, ContactLayout.hasThreeActive(contacts, count: count) {
                let now = ProcessInfo.processInfo.systemUptime
                if lastThree?.device == id {
                    lastThree?.lastSample = now
                } else {
                    lastThree = ThreeFingerContact(device: id, began: now, lastSample: now)
                }
            } else if lastThree?.device == id {
                lastThree = nil
            }
        }
        guard count >= 4 || tracking.contains(id) else { return }
        let sample = PinchFrame(contacts, count: count)
        if sample != nil {
            tracking.insert(id)
        } else if tracking.remove(id) == nil {
            return
        }
        DispatchQueue.main.async { receiver(id, sample) }
    }
}

private final class TouchSession {
    private static let callback: TouchAPI.Callback = { device, contacts, count, _, _ in
        if let device { ContactRelay.shared.receive(device, contacts, count) }
    }
    private let api: TouchAPI
    private let list: CFArray // owns the device references until after MTDeviceStop
    private var devices: [TouchAPI.Device] = []

    init?(_ receiver: @escaping ContactRelay.Receiver) {
        guard let api = TouchAPI.shared, let list = api.devices()?.takeRetainedValue() else { return nil }
        self.api = api
        self.list = list
        for i in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, i), !devices.contains(device) else { continue }
            var a: Int32 = 0, b: Int32 = 0
            if let dimensions = api.dimensions, dimensions(device, &a, &b) == 0,
               min(a, b) < 10 { continue } // Touch Bar or narrow sensor
            ContactRelay.shared.set(device, receiver: receiver)
            api.register(device, Self.callback)
            api.start(device, 0)
            if api.running?(device) == false {
                detach(device)
            } else {
                devices.append(device)
            }
        }
        if devices.isEmpty { return nil }
    }

    private func detach(_ device: TouchAPI.Device) {
        ContactRelay.shared.set(device, receiver: nil)
        api.unregister(device, Self.callback)
        api.stop(device)
    }
    deinit {
        for device in devices { detach(device) }
    }
}

@MainActor
final class PinchMonitor: NSObject {
    var onProgress: ((CGFloat) -> Void)?
    var onEnd: ((Bool) -> Void)?
    var isPresented: (() -> Bool)?

    private var session: TouchSession?
    var isConnected: Bool { session != nil }
    var activeDragContact: ThreeFingerContact? { ContactRelay.shared.activeContact }
    func setDragDetection(_ enabled: Bool) { ContactRelay.shared.setDragDetection(enabled) }
    private var generation = 0
    private var stroke: PinchStroke?
    private var source: UInt?
    private var fourEnabled = true
    private var fiveEnabled = true
    private var enabled = false
    private var lastSample: TimeInterval = 0
    private var watching = false

    func setEnabledFingers(four: Bool, five: Bool) {
        fourEnabled = four
        fiveEnabled = five
        if let stroke, !allows(stroke.initial) {
            cancelUntilLift()
        }
    }

    func cancelUntilLift() {
        finish(cancelled: true, waitForLift: true)
    }

    private func allows(_ frame: PinchFrame) -> Bool {
        frame.activeCount == 4 ? fourEnabled : fiveEnabled
    }

    @discardableResult
    func start() -> Bool {
        if !enabled {
            enabled = true
            let center = NSWorkspace.shared.notificationCenter
            center.addObserver(self, selector: #selector(sleeping(_:)), name: NSWorkspace.willSleepNotification, object: nil)
            center.addObserver(self, selector: #selector(waking(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        }
        if session == nil {
            generation &+= 1
            session = TouchSession { [weak self, generation] id, frame in
                guard let self, self.generation == generation, self.session != nil else { return }
                self.consume(id, frame)
            }
        }
        return session != nil
    }

    func stop() {
        enabled = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        disconnect()
    }

    private func disconnect() {
        generation &+= 1
        session = nil
        finish(cancelled: true)
    }

    @objc private func sleeping(_ notification: Notification) { disconnect() }

    @objc private func waking(_ notification: Notification) {
        disconnect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, generation] in
            guard let self, self.enabled, self.generation == generation else { return }
            self.start()
        }
    }

    private func consume(_ id: UInt, _ frame: PinchFrame?) {
        guard source == nil || source == id else { return }
        guard let frame else { finish(cancelled: false); return }
        lastSample = ProcessInfo.processInfo.systemUptime
        if source == nil {
            // When only five is enabled, wait for the last finger to land.
            guard fourEnabled || (frame.activeCount == 5 && fiveEnabled) else { return }
            source = id
            if allows(frame) {
                stroke = PinchStroke(initial: frame, wasVisible: isPresented?() ?? false)
            }
            if !watching { watchForDisconnect() }
            return
        }
        // Retain the source until fewer than four contacts remain. In
        // particular, lifting one of five must never start a four-finger pinch.
        guard let current = stroke else { return }
        if current.initial.activeCount != frame.activeCount {
            if frame.activeCount == 4 {
                finish(cancelled: false, waitForLift: true)
            } else if fiveEnabled {
                stroke?.addFifthFinger(frame)
            } else {
                finish(cancelled: true, waitForLift: true)
            }
            return
        }
        guard current.initial.fingers == frame.fingers else {
            finish(cancelled: true, waitForLift: true)
            return
        }
        if let value = stroke?.advance(frame) { onProgress?(value) }
    }

    // A disconnected trackpad may never deliver its final lift-off frame.
    // Schedule at most one check at a time, and none while idle.
    private func watchForDisconnect() {
        watching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.watching = false
            guard self.source != nil else { return }
            if ProcessInfo.processInfo.systemUptime - self.lastSample >= 0.8 {
                self.finish(cancelled: true)
            } else {
                self.watchForDisconnect()
            }
        }
    }

    private func finish(cancelled: Bool, waitForLift: Bool = false) {
        let current = stroke
        if !waitForLift { source = nil }
        stroke = nil
        guard let current, current.progress != nil else { return }
        onEnd?(cancelled ? current.wasVisible : current.destination)
    }
}
