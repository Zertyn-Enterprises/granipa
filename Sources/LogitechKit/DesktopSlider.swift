import AppKit

/// Moves between desktops the way a three-finger trackpad swipe does.
///
/// macOS drops a "move left/right a space" shortcut that arrives while the
/// desktop is still sliding the other way, so going there and straight back
/// ended on the wrong desktop. A swipe can be turned round halfway. There is no
/// public call for it; the event layout is the one macOS 27 reads, worked out
/// by Mac Mouse Fix and OpenLogi, and `init` fails where it does not exist.
@MainActor
final class DesktopSlider {
    private enum Phase: UInt32 { case began = 1, changed = 2, ended = 4 }

    private typealias Create = @convention(c) (AnyObject, Selector, UInt32, UInt64, UInt64) -> Unmanaged<AnyObject>?
    private typealias Allocate = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
    private typealias SetOptions = @convention(c) (AnyObject, Selector, UInt32) -> Void
    private typealias SetInteger = @convention(c) (AnyObject, Selector, Int, UInt32) -> Void
    private typealias SetDouble = @convention(c) (AnyObject, Selector, Double, UInt32) -> Void
    private typealias Append = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias Attach = @convention(c) (CGEvent, UnsafeRawPointer) -> Void

    private static let create = NSSelectorFromString("initWithType:timestamp:senderID:")
    private static let setOptions = NSSelectorFromString("setOptions:")
    private static let setInteger = NSSelectorFromString("setIntegerValue:forField:")
    private static let setDouble = NSSelectorFromString("setDoubleValue:forField:")
    private static let append = NSSelectorFromString("appendEvent:")
    /// Share of the distance left after each frame.
    private static let remaining = 0.85
    private static let velocityType: UInt32 = 9
    private static let swipeType: UInt32 = 23

    private let eventClass: AnyClass
    private let send: UnsafeMutableRawPointer
    private let attach: Attach
    private let tag: Int64
    private var slide: Task<Void, Never>?
    /// How far the slide under way has gone, in desktops; positive is right.
    private var progress: Double?

    init?(tag: Int64) {
        let symbols = UnsafeMutableRawPointer(bitPattern: -2)
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
            let eventClass = NSClassFromString("HIDEvent"),
            [Self.create, Self.setOptions, Self.setInteger, Self.setDouble, Self.append]
                .allSatisfy({ class_getInstanceMethod(eventClass, $0) != nil }),
            let send = dlsym(symbols, "objc_msgSend"),
            let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
            let attach = dlsym(skyLight, "SLEventSetIOHIDEvent")
        else { return nil }
        self.eventClass = eventClass
        self.send = send
        self.attach = unsafeBitCast(attach, to: Attach.self)
        self.tag = tag
    }

    func move(right: Bool) {
        finish()
        let sign = right ? 1.0 : -1.0
        var left = Self.remaining
        step(.began, sign * (1 - left))
        slide = Task {
            // Each frame covers part of what is left, so it eases out.
            while left >= 0.05 {
                try? await Task.sleep(for: .microseconds(16_600))
                if Task.isCancelled { return }
                left *= Self.remaining
                step(.changed, sign * (1 - left))
            }
            finish()
        }
    }

    private func step(_ phase: Phase, _ progress: Double) {
        self.progress = progress
        post(phase, progress)
    }

    /// Lets go of the slide under way; the Dock completes it from there.
    func finish() {
        slide?.cancel()
        slide = nil
        guard let progress else { return }
        self.progress = nil
        post(.ended, progress)
    }

    private func post(_ phase: Phase, _ progress: Double) {
        guard let swipe = event(Self.swipeType), let carrier = CGEvent(source: nil),
            let type = CGEventType(rawValue: 30)
        else { return }
        // The sign follows the "natural scrolling" setting, on unless changed.
        let natural = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
        let signed = natural ? -progress : progress
        let field = Self.swipeType << 16
        let integer = unsafeBitCast(send, to: SetInteger.self)
        let double = unsafeBitCast(send, to: SetDouble.self)
        unsafeBitCast(send, to: SetOptions.self)(swipe, Self.setOptions, phase.rawValue << 24)
        integer(swipe, Self.setInteger, 1, field | 1)
        integer(swipe, Self.setInteger, 3, field | 5)
        double(swipe, Self.setDouble, signed, field | 2)
        if phase == .ended, let velocity = event(Self.velocityType) {
            // Fast enough for the Dock to complete the move, never spring back.
            let speed = signed < 0 ? -9999.0 : 9999.0
            double(velocity, Self.setDouble, speed, Self.velocityType << 16)
            double(velocity, Self.setDouble, speed, Self.velocityType << 16 | 1)
            unsafeBitCast(send, to: Append.self)(swipe, Self.append, velocity)
        }
        carrier.type = type
        attach(carrier, Unmanaged.passUnretained(swipe).toOpaque())
        carrier.setIntegerValueField(.eventSourceUserData, value: tag)
        carrier.post(tap: .cgSessionEventTap)
    }

    private func event(_ type: UInt32) -> AnyObject? {
        // `init` takes over the reference `alloc` returns.
        guard let raw = unsafeBitCast(send, to: Allocate.self)(eventClass, NSSelectorFromString("alloc"))
        else { return nil }
        return unsafeBitCast(send, to: Create.self)(raw.takeUnretainedValue(), Self.create, type, 0, 0)?
            .takeRetainedValue()
    }
}
