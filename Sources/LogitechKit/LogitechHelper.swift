import AppKit
import IOKit.hid
import os

/// The process that owns the mouse and keyboard. It is separate so that a
/// failure here cannot end a recording. Grañipa talks to it over stdin/stdout,
/// and it gives the devices back when Grañipa goes away.
@MainActor
public final class LogitechHelper {
    /// MX Master 3S and MX Keys Mini (also "for Business"), over Bluetooth.
    private static let supported: Set<Int> = [0xB034, 0xB369, 0xB36E]

    private static let log = Logger(subsystem: "com.zertyn.granipa", category: "logitech-helper")

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var devices: [IOHIDDevice: LogitechDevice] = [:]
    private var config = LogitechConfig()
    private var performer = ActionPerformer()
    private var input = LineBuffer()
    private var signals: [DispatchSourceSignal] = []
    private var isStopping = false

    public static func run() -> Never {
        let helper = LogitechHelper()
        helper.start()
        withExtendedLifetime(helper) { CFRunLoopRun() }
        exit(EXIT_SUCCESS)
    }

    private func start() {
        // Writing after Grañipa is gone must not kill us before cleaning up.
        signal(SIGPIPE, SIG_IGN)
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.stop() }
            }
            source.resume()
            signals.append(source)
        }
        FileHandle.standardInput.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { data.isEmpty ? self.stop() : self.receive(data) }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyConfig() }
        }
        openDevices()
    }

    private func openDevices() {
        IOHIDManagerSetDeviceMatching(
            manager,
            [
                kIOHIDVendorIDKey: 0x046D, kIOHIDDeviceUsagePageKey: 0xFF43,
                kIOHIDDeviceUsageKey: 0x0202,
            ] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(
            manager,
            { context, _, _, device in
                guard let context else { return }
                MainActor.assumeIsolated {
                    Unmanaged<LogitechHelper>.fromOpaque(context).takeUnretainedValue().add(device)
                }
            }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(
            manager,
            { context, _, _, device in
                guard let context else { return }
                MainActor.assumeIsolated {
                    Unmanaged<LogitechHelper>.fromOpaque(context).takeUnretainedValue().remove(device)
                }
            }, context)
        IOHIDManagerScheduleWithRunLoop(
            manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    private func add(_ hid: IOHIDDevice) {
        guard devices[hid] == nil,
            let product = IOHIDDeviceGetProperty(hid, kIOHIDProductIDKey as CFString) as? Int,
            Self.supported.contains(product)
        else { return }
        guard IOHIDDeviceOpen(hid, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
                send(.inputMonitoringDenied)
            }
            return
        }
        let name = IOHIDDeviceGetProperty(hid, kIOHIDProductKey as CFString) as? String ?? "Logitech"
        let device = LogitechDevice(hid: hid, name: name) { [weak self] in self?.handle($0) }
        devices[hid] = device
        if config.enabled { device.apply(config) { [weak self] in self?.reportDevices() } }
    }

    private func remove(_ hid: IOHIDDevice) {
        guard let device = devices.removeValue(forKey: hid) else { return }
        device.close()
        reportDevices()
    }

    private func applyConfig() {
        guard !isStopping else { return }
        for device in devices.values {
            device.apply(config) { [weak self] in self?.reportDevices() }
        }
    }

    // MARK: Talking to Grañipa

    private func receive(_ data: Data) {
        for line in input.append(data) {
            switch try? JSONDecoder().decode(LogitechCommand.self, from: line) {
            case .configure(let new):
                config = new
                applyConfig()
            case .perform(let action): performer.perform(action)
            case nil: break
            }
        }
    }

    private func send(_ event: LogitechEvent) {
        guard var line = try? JSONEncoder().encode(event) else { return }
        line.append(0x0A)
        try? FileHandle.standardOutput.write(contentsOf: line)
    }

    private func reportDevices() {
        send(.devices(devices.values.filter(\.isReady).map(\.name).sorted()))
    }

    /// Hands every control back, then exits. A device that is asleep or gone
    /// forgets our settings by itself, so it is not waited for long.
    private func stop() {
        guard !isStopping else { return }
        isStopping = true
        var native = LogitechConfig()
        native.bindings = [:]
        var left = devices.count
        guard config.enabled, left > 0 else { exit(EXIT_SUCCESS) }
        for device in devices.values {
            device.apply(native) {
                left -= 1
                if left == 0 { exit(EXIT_SUCCESS) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(EXIT_SUCCESS) }
    }

    // MARK: Input

    private func handle(_ input: LogitechDevice.Input) {
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        switch input {
        case .press(let control):
            perform(config.action(for: control, app: app), for: control)
        case .swipe(let direction):
            let control: LogitechControl =
                switch direction {
                case .up: .gestureUp
                case .down: .gestureDown
                case .left: .gestureLeft
                case .right: .gestureRight
                }
            let action = config.action(for: control, app: app)
            Self.log.notice("swipe \(control.rawValue, privacy: .public): \(action.rawValue, privacy: .public)")
            perform(action, for: control)
        case .thumbStep(let forward):
            let action = config.action(for: .thumbWheel, app: app)
            performer.perform(action, forward: forward)
        case .thumbScroll(let lines):
            if config.action(for: .thumbWheel, app: app) == .native {
                performer.scrollSideways(lines: lines)
            }
        }
    }

    private func perform(_ action: LogitechAction, for control: LogitechControl) {
        switch (action, control) {
        case (.actionsRing, _): send(.showRing)
        // Taken over for another app, so this one needs the usual effect.
        case (.native, .back): performer.perform(.back)
        case (.native, .forward): performer.perform(.forward)
        default: performer.perform(action)
        }
    }
}
