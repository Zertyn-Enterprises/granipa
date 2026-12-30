import AppKit
import Carbon.HIToolbox

/// Carries out what a button is set to do. Needs Accessibility.
@MainActor
struct ActionPerformer {
    /// Same mark as PasteService, so Grañipa's own shortcuts ignore these keys.
    private static let eventTag: Int64 = 0x4752_4E50

    private var pendingLines = 0.0
    private let slider = DesktopSlider(tag: eventTag)

    func perform(_ action: LogitechAction, forward: Bool = true) {
        switch action {
        case .native, .nothing, .actionsRing: break
        case .back: navigate(forward: false)
        case .forward: navigate(forward: true)
        case .missionControl: tellDock("com.apple.expose.awake")
        case .appExpose: tellDock("com.apple.expose.front.awake")
        case .showDesktop: tellDock("com.apple.showdesktop.awake")
        case .previousDesktop: switchDesktop(right: false)
        case .nextDesktop: switchDesktop(right: true)
        case .captureRegion: press(kVK_ANSI_4, [.maskCommand, .maskControl, .maskShift])
        case .calculator:
            NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: "/System/Applications/Calculator.app"),
                configuration: NSWorkspace.OpenConfiguration())
        case .cut: press(kVK_ANSI_X, .maskCommand)
        case .copy: press(kVK_ANSI_C, .maskCommand)
        case .paste: press(kVK_ANSI_V, .maskCommand)
        case .undo: press(kVK_ANSI_Z, .maskCommand)
        case .redo: press(kVK_ANSI_Z, [.maskCommand, .maskShift])
        case .switchTabs: press(kVK_Tab, forward ? .maskControl : [.maskControl, .maskShift])
        }
    }

    private func switchDesktop(right: Bool) {
        guard let slider else {
            press(right ? kVK_RightArrow : kVK_LeftArrow, .maskControl)
            return
        }
        slider.move(right: right)
    }

    /// Leaves nothing half done before the helper exits.
    func finish() { slider?.finish() }

    mutating func scrollSideways(lines: Double) {
        guard let event = CGEvent(
            scrollWheelEvent2Source: Self.source, units: .line, wheelCount: 2, wheel1: 0, wheel2: 0,
            wheel3: 0)
        else { return }
        // Whole lines for old apps, the exact fraction for the rest.
        pendingLines -= lines
        let whole = pendingLines.rounded(.towardZero)
        pendingLines -= whole
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(whole))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -lines)
        post(event)
    }

    // MARK: Keys

    private static let source = CGEventSource(stateID: .hidSystemState)
    private static let modifiers: [(CGEventFlags, Int)] = [
        (.maskCommand, kVK_Command), (.maskControl, kVK_Control), (.maskShift, kVK_Shift),
    ]

    /// macOS only recognises its own shortcuts when the modifier keys are
    /// pressed too, and arrow keys only with the flags a real keyboard sets.
    private func press(_ key: Int, _ flags: CGEventFlags) {
        let needed = Self.modifiers.filter { flags.contains($0.0) }
        var held: CGEventFlags = []
        for (flag, modifier) in needed {
            held.insert(flag)
            postKey(modifier, down: true, held)
        }
        let isArrow = key == kVK_LeftArrow || key == kVK_RightArrow
        let keyFlags = isArrow ? held.union([.maskNumericPad, .maskSecondaryFn]) : held
        postKey(key, down: true, keyFlags)
        postKey(key, down: false, keyFlags)
        for (flag, modifier) in needed.reversed() {
            held.remove(flag)
            postKey(modifier, down: false, held)
        }
    }

    private func postKey(_ key: Int, down: Bool, _ flags: CGEventFlags) {
        guard let event = CGEvent(
            keyboardEventSource: Self.source, virtualKey: CGKeyCode(key), keyDown: down)
        else { return }
        event.flags = flags
        post(event)
    }

    private func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
        event.post(tap: .cghidEventTap)
    }

    // MARK: Back and forward

    /// Browsers and most apps follow the extra mouse buttons. Safari does not,
    /// so its toolbar button is pressed instead.
    private func navigate(forward: Bool) {
        if let app = NSWorkspace.shared.frontmostApplication,
            app.bundleIdentifier == "com.apple.Safari",
            pressSafariButton(forward: forward, pid: app.processIdentifier)
        {
            return
        }
        guard let location = CGEvent(source: nil)?.location else { return }
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            guard let event = CGEvent(
                mouseEventSource: Self.source, mouseType: type, mouseCursorPosition: location,
                mouseButton: .center)
            else { return }
            event.setIntegerValueField(.mouseEventButtonNumber, value: forward ? 4 : 3)
            post(event)
        }
    }

    private func pressSafariButton(forward: Bool, pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let names =
            forward
            ? ["ForwardButton", "BackForwardToolbarButton_Forward"]
            : ["BackButton", "BackForwardToolbarButton_Back"]
        guard let window = Self.value(app, kAXFocusedWindowAttribute),
            CFGetTypeID(window) == AXUIElementGetTypeID(),
            let button = Self.button(in: window as! AXUIElement, named: names, depth: 6)
        else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    private static func button(in element: AXUIElement, named names: [String], depth: Int) -> AXUIElement? {
        guard depth > 0 else { return nil }
        switch value(element, kAXRoleAttribute) as? String {
        case "AXSplitGroup", "AXTabGroup", "AXOpaqueProviderGroup", "AXRadioButton": return nil
        case "AXButton":
            let id = value(element, kAXIdentifierAttribute) as? String
            return id.map(names.contains) == true ? element : nil
        default: break
        }
        let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        return children.lazy.compactMap { button(in: $0, named: names, depth: depth - 1) }.first
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        return result
    }

    // MARK: Dock

    /// Mission Control and friends have no public call; this is the one the
    /// Dock itself listens to, and it does nothing if Apple removes it.
    private func tellDock(_ message: String) {
        typealias Send = @convention(c) (CFString, Int32) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification")
        else { return }
        _ = unsafeBitCast(symbol, to: Send.self)(message as CFString, 0)
    }
}
