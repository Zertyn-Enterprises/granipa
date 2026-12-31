import AppKit
import os
import IOKit.hid

/// One connected device: sets it up, listens to it and gives it back.
/// It only ever opens Logitech's own channel, never what is typed.
@MainActor
final class LogitechDevice {
    enum Input {
        case press(LogitechControl)
        case swipe(GestureTracker.Direction)
        case thumbStep(forward: Bool)
        case thumbScroll(lines: Double)
    }

    private static let log = Logger(subsystem: "com.zertyn.granipa", category: "logitech-helper")
    private static let gestureButton: UInt16 = 0x00C3
    private static let controls: [UInt16: LogitechControl] = [
        0x0053: .back, 0x0056: .forward, 0x00C4: .wheelButton,
        gestureButton: .gestureClick,
        0x0108: .emojiKey, 0x010A: .screenCaptureKey,
    ]
    private static let gestures: [LogitechControl] = [
        .gestureClick, .gestureUp, .gestureDown, .gestureLeft, .gestureRight,
    ]

    let name: String
    private(set) var isReady = false
    private let hid: IOHIDDevice
    private let onInput: (Input) -> Void
    private let report = UnsafeMutablePointer<UInt8>.allocate(capacity: HIDPP.longLength)
    private var features: [HIDPP.Feature: UInt8] = [:]
    private var waiting: [HIDPP.Call: CheckedContinuation<[UInt8]?, Never>] = [:]
    /// Tells a request's timeout from that of an earlier, identical one.
    private var tickets: [HIDPP.Call: Int] = [:]
    private var lastTicket = 0
    private var setup: Task<Void, Never>?
    private var config = LogitechConfig()

    private var pressed: Set<UInt16> = []
    private var gesture = GestureTracker()
    private var thumb = ThumbWheelTracker()
    private var thumbForwardIsPositive = true
    private var thumbLinesPerStep = 1.0
    /// Whether the wheel direction is ours to put back.
    private var changedScroll = false

    init(hid: IOHIDDevice, name: String, onInput: @escaping (Input) -> Void) {
        self.hid = hid
        self.name = name
        self.onInput = onInput
        IOHIDDeviceRegisterInputReportCallback(
            hid, report, HIDPP.longLength,
            { context, _, _, _, _, bytes, length in
                guard let context else { return }
                let received = Array(UnsafeBufferPointer(start: bytes, count: length))
                MainActor.assumeIsolated {
                    Unmanaged<LogitechDevice>.fromOpaque(context).takeUnretainedValue()
                        .receive(received)
                }
            },
            Unmanaged.passUnretained(self).toOpaque())
    }

    /// Call once the device is gone or about to be dropped.
    func close() {
        setup?.cancel()
        IOHIDDeviceRegisterInputReportCallback(hid, report, HIDPP.longLength, nil, nil)
        waiting.values.forEach { $0.resume(returning: nil) }
        waiting = [:]
        report.deallocate()
    }

    // MARK: Setup

    func apply(_ config: LogitechConfig, then done: @escaping () -> Void) {
        self.config = config
        let previous = setup
        previous?.cancel()
        setup = Task {
            await previous?.value
            // A device that just woke up can miss the first requests.
            for attempt in 0..<4 where !Task.isCancelled {
                if attempt > 0 { try? await Task.sleep(for: .seconds(attempt)) }
                if await configure() {
                    isReady = true
                    done()
                    return
                }
            }
        }
    }

    private func configure() async -> Bool {
        if features.isEmpty {
            var found: [HIDPP.Feature: UInt8] = [:]
            for feature in HIDPP.Feature.allCases {
                guard let reply = await call(0, 0, HIDPP.bytes(feature.rawValue)) else { return false }
                if reply[0] != 0 { found[feature] = reply[0] }
            }
            features = found
        }
        guard let controls = features[.controls] else { return false }
        pressed = []

        var present: Set<UInt16> = []
        guard let count = await call(controls, 0) else { return false }
        for index in 0..<count[0] {
            guard let row = await call(controls, 1, [index]) else { return false }
            present.insert(UInt16(row[0]) << 8 | UInt16(row[1]))
        }
        for (id, control) in Self.controls where present.contains(id) {
            let isGesture = id == Self.gestureButton
            let wanted =
                isGesture ? Self.gestures.contains(where: config.takesOver) : config.takesOver(control)
            let parameters = HIDPP.controlReporting(id, diverted: wanted, movement: isGesture)
            guard await call(controls, 3, parameters) != nil else { return false }
        }

        if let wheel = features[.thumbWheel] {
            guard let info = await call(wheel, 0) else { return false }
            thumbForwardIsPositive = info[4] & 1 == 1
            let native = HIDPP.int16(info, 0)
            let diverted = HIDPP.int16(info, 2)
            thumbLinesPerStep = native > 0 && diverted > 0 ? Double(native) / Double(diverted) : 1
            guard await call(wheel, 2, [config.takesOver(.thumbWheel) ? 1 : 0, 0]) != nil else { return false }
        }
        if let wheel = features[.wheel], config.invertScroll || changedScroll {
            guard let mode = await call(wheel, 1) else { return false }
            let flags = config.invertScroll ? mode[0] | 0b100 : mode[0] & ~0b100
            guard await call(wheel, 2, [flags, mode[1], mode[2]]) != nil else { return false }
            changedScroll = config.invertScroll
        }
        if let dpi = features[.dpi], let value = config.dpi, let value = UInt16(exactly: value) {
            guard await call(dpi, 3, [0] + HIDPP.bytes(value)) != nil else { return false }
        }
        return true
    }

    // MARK: Requests

    private func call(_ feature: UInt8, _ function: UInt8, _ parameters: [UInt8] = []) async -> [UInt8]? {
        guard !Task.isCancelled else { return nil }
        let call = HIDPP.Call(feature: feature, function: function)
        let bytes = HIDPP.request(call, parameters)
        return await withCheckedContinuation { continuation in
            waiting[call] = continuation
            let status = IOHIDDeviceSetReport(
                hid, kIOHIDReportTypeOutput, CFIndex(HIDPP.longReport), bytes, bytes.count)
            guard status == kIOReturnSuccess else {
                finish(call, nil)
                return
            }
            lastTicket += 1
            let ticket = lastTicket
            tickets[call] = ticket
            Task {
                try? await Task.sleep(for: .seconds(2))
                if tickets[call] == ticket { finish(call, nil) }
            }
        }
    }

    private func finish(_ call: HIDPP.Call, _ payload: [UInt8]?) {
        tickets[call] = nil
        waiting.removeValue(forKey: call)?.resume(returning: payload)
    }

    // MARK: Input

    private func receive(_ bytes: [UInt8]) {
        switch HIDPP.parse(bytes) {
        case .reply(let call, let payload): finish(call, payload)
        case .failure(let call): finish(call, nil)
        case .event(let call, let payload): handle(call, payload)
        case nil: break
        }
    }

    private func handle(_ event: HIDPP.Call, _ payload: [UInt8]) {
        let now = ProcessInfo.processInfo.systemUptime
        if event.feature == features[.controls] {
            if event.function == 0 {
                buttonsChanged(HIDPP.pressedControls(payload), at: now)
            } else if event.function == 1,
                let swipe = gesture.move(HIDPP.int16(payload, 0), HIDPP.int16(payload, 2), at: now)
            {
                onInput(.swipe(swipe))
            }
        } else if event.feature == features[.thumbWheel], event.function == 0 {
            let rotation = HIDPP.int16(payload, 0) * (thumbForwardIsPositive ? 1 : -1)
            guard rotation != 0 else { return }
            onInput(.thumbScroll(lines: Double(rotation) * thumbLinesPerStep))
            if let step = thumb.rotate(rotation, at: now) { onInput(.thumbStep(forward: step > 0)) }
        } else if event.feature == features[.reconnected], event.function == 0 {
            // The device forgot everything we set.
            isReady = false
            apply(config) {}
        }
    }

    /// The ones that do something in the app in front.
    private func gestureDirections() -> Set<GestureTracker.Direction> {
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return Set(GestureTracker.Direction.allCases.filter {
            ![.nothing, .native].contains(config.action(for: $0.control, app: app))
        })
    }

    private func buttonsChanged(_ current: Set<UInt16>, at time: TimeInterval) {
        for id in current.subtracting(pressed) {
            if id == Self.gestureButton {
                gesture.press(at: time, directions: gestureDirections())
            } else if let control = Self.controls[id] {
                onInput(.press(control))
            }
        }
        if pressed.contains(Self.gestureButton), !current.contains(Self.gestureButton) {
            let release = gesture.release()
            if release != .nothing {
                Self.log.notice("released at \(self.gesture.x), \(self.gesture.y)")
            }
            switch release {
            case .click: onInput(.press(.gestureClick))
            case .swipe(let direction): onInput(.swipe(direction))
            case .nothing: break
            }
        }
        pressed = current
    }
}

extension GestureTracker.Direction {
    var control: LogitechControl {
        switch self {
        case .up: .gestureUp
        case .down: .gestureDown
        case .left: .gestureLeft
        case .right: .gestureRight
        }
    }
}
