import AppKit
import Carbon.HIToolbox
import Foundation
import Synchronization
import os

enum HotkeyBinding {
    /// Carbon `RegisterEventHotKey` never delivers modifier-only keys (Right Option,
    /// Right Command, …). Those need `flagsChanged`. Combos still use Carbon.
    static func modifierFlag(forKeyCode keyCode: UInt32) -> NSEvent.ModifierFlags? {
        switch Int(keyCode) {
        case Int(kVK_RightOption), Int(kVK_Option): .option
        case Int(kVK_RightCommand), Int(kVK_Command): .command
        case Int(kVK_RightControl), Int(kVK_Control): .control
        case Int(kVK_RightShift), Int(kVK_Shift): .shift
        default: nil
        }
    }

    static func isModifierOnly(keyCode: UInt32, modifiers: UInt32) -> Bool {
        modifiers == 0 && modifierFlag(forKeyCode: keyCode) != nil
    }

    static func eventReportsModifierDown(
        keyCode: UInt32, flags: NSEvent.ModifierFlags
    ) -> Bool {
        let mask: UInt
        switch Int(keyCode) {
        case Int(kVK_RightOption): mask = UInt(NX_DEVICERALTKEYMASK)
        case Int(kVK_Option): mask = UInt(NX_DEVICELALTKEYMASK)
        case Int(kVK_RightCommand): mask = UInt(NX_DEVICERCMDKEYMASK)
        case Int(kVK_Command): mask = UInt(NX_DEVICELCMDKEYMASK)
        case Int(kVK_RightControl): mask = UInt(NX_DEVICERCTLKEYMASK)
        case Int(kVK_Control): mask = UInt(NX_DEVICELCTLKEYMASK)
        case Int(kVK_RightShift): mask = UInt(NX_DEVICERSHIFTKEYMASK)
        case Int(kVK_Shift): mask = UInt(NX_DEVICELSHIFTKEYMASK)
        default: return false
        }
        return flags.rawValue & mask != 0
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        let f = flags.intersection(.deviceIndependentFlagsMask)
        var carbon: UInt32 = 0
        if f.contains(.control) { carbon |= UInt32(controlKey) }
        if f.contains(.option) { carbon |= UInt32(optionKey) }
        if f.contains(.shift) { carbon |= UInt32(shiftKey) }
        if f.contains(.command) { carbon |= UInt32(cmdKey) }
        return carbon
    }

    static func modifierGlyph(_ carbon: UInt32) -> String {
        var glyph = ""
        if carbon & UInt32(controlKey) != 0 { glyph += "⌃" }
        if carbon & UInt32(optionKey) != 0 { glyph += "⌥" }
        if carbon & UInt32(shiftKey) != 0 { glyph += "⇧" }
        if carbon & UInt32(cmdKey) != 0 { glyph += "⌘" }
        return glyph
    }
}

/// Press/chord/release for a modifier-only key. A non-modifier key going down
/// while it is held means the user typed a shortcut (Right ⌘+C, ⌥+e), so that
/// press is a chord: reported once, and its release is swallowed.
struct ModifierGesture: Equatable {
    enum Event { case modifierDown, modifierUp, otherKeyDown }
    enum Output: Equatable { case press, release, chord }

    private(set) var held = false
    private var chorded = false

    mutating func handle(_ event: Event) -> Output? {
        switch event {
        case .modifierDown:
            guard !held else { return nil }
            held = true
            chorded = false
            return .press
        case .otherKeyDown:
            guard held, !chorded else { return nil }
            chorded = true
            return .chord
        case .modifierUp:
            guard held else { return nil }
            held = false
            return chorded ? nil : .release
        }
    }
}

// Carbon hotkeys need no Accessibility permission. Modifier-only holds (the
// default Right Option dictation key) cannot use Carbon; they use NSEvent
// flagsChanged, which needs Accessibility to see keys in other apps.
final class HotkeyManager: @unchecked Sendable {
    static let shared = HotkeyManager()
    private static let log = Logger(subsystem: "com.zertyn.granipa", category: "hotkey")

    private struct Handler {
        var onPress: @MainActor (TimeInterval) -> Void
        var onRelease: (@MainActor (TimeInterval) -> Void)?
        var onChord: (@MainActor () -> Void)?
    }

    private struct ModifierSpec {
        var keyCode: UInt32
    }

    private struct FastFilterState {
        var watchedKeyCodes: Set<UInt32> = []
        var heldKeyCodes: Set<UInt32> = []
    }

    private let fastFilter = Mutex(FastFilterState())
    private var handlers: [UInt32: Handler] = [:]
    private var hotkeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var modifierSpecs: [UInt32: ModifierSpec] = [:]
    private var modifierGestures: [UInt32: ModifierGesture] = [:]
    private var keyDown: [UInt32: Bool] = [:]
    private var eventHandler: EventHandlerRef?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    #if DEBUG
        private var testBoundIDs: Set<UInt32> = []
    #endif

    func register(
        id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping @MainActor () -> Void
    ) {
        register(
            id: id, keyCode: keyCode, modifiers: modifiers,
            onPress: { _ in handler() }, onRelease: nil)
    }

    func register(
        id: UInt32,
        keyCode: UInt32,
        modifiers: UInt32,
        onPress: @escaping @MainActor (TimeInterval) -> Void,
        onRelease: (@MainActor (TimeInterval) -> Void)?,
        onChord: (@MainActor () -> Void)? = nil
    ) {
        unregister(id: id)
        handlers[id] = Handler(onPress: onPress, onRelease: onRelease, onChord: onChord)
        if HotkeyBinding.isModifierOnly(keyCode: keyCode, modifiers: modifiers) {
            modifierSpecs[id] = ModifierSpec(keyCode: keyCode)
            modifierGestures[id] = ModifierGesture()
            syncFastFilter()
            refreshModifierMonitors()
            return
        }
        keyDown[id] = false
        installIfNeeded()
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x47524E50), id: id)
        let status = RegisterEventHotKey(
            keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status != noErr {
            Self.log.error("RegisterEventHotKey id=\(id) status=\(status)")
        }
        if let ref {
            hotkeyRefs[id] = ref
        }
    }

    func unregister(id: UInt32) {
        #if DEBUG
            let testBound = testBoundIDs.remove(id) != nil
        #else
            let testBound = false
        #endif
        if let ref = hotkeyRefs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
        let hadModifier = modifierSpecs.removeValue(forKey: id) != nil
        modifierGestures.removeValue(forKey: id)
        keyDown.removeValue(forKey: id)
        handlers.removeValue(forKey: id)
        if hadModifier {
            syncFastFilter()
            if !testBound {
                refreshModifierMonitors()
            }
        }
    }

    private func syncFastFilter() {
        let codes = Set(modifierSpecs.values.map(\.keyCode))
        let held = Set(modifierSpecs.compactMap { id, spec in
            modifierGestures[id]?.held == true ? spec.keyCode : nil
        })
        fastFilter.withLock {
            $0.watchedKeyCodes = codes
            $0.heldKeyCodes = held
        }
    }

    private func refreshModifierMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        guard !modifierSpecs.isEmpty else { return }
        // keyDown only marks a held modifier as part of a chord; it is never consumed.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) {
            [weak self] event in
            self?.handleModifierEvent(event)
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) {
            [weak self] event in
            self?.handleModifierEvent(event)
        }
        if globalMonitor == nil {
            Self.log.error("flagsChanged global monitor nil — grant Accessibility for Right Option dictation")
        }
    }

    private func handleModifierEvent(_ event: NSEvent) {
        let code = UInt32(event.keyCode)
        let isKeyDown = event.type == .keyDown
        let modifierDown =
            !isKeyDown
            && HotkeyBinding.eventReportsModifierDown(keyCode: code, flags: event.modifierFlags)
        // Skip >99% of system-wide keystrokes without allocating a Swift Task
        // when no registered modifier key is held or touched. Update held state
        // synchronously on flagsChanged so an immediate chord (e.g. Right ⌘+C)
        // in the same run-loop turn is never dropped before the Task executes.
        let isRelevant = fastFilter.withLock { state in
            if isKeyDown {
                return !state.heldKeyCodes.isEmpty
            }
            guard state.watchedKeyCodes.contains(code) else { return false }
            if modifierDown {
                state.heldKeyCodes.insert(code)
            } else {
                state.heldKeyCodes.remove(code)
            }
            return true
        }
        guard isRelevant else { return }

        let gestureEvent: ModifierGesture.Event =
            if isKeyDown {
                .otherKeyDown
            } else if modifierDown {
                .modifierDown
            } else {
                .modifierUp
            }
        // Hardware time, captured before the MainActor hop so overlay/UI
        // stalls cannot turn a tap into a hold.
        let timestamp = event.timestamp
        Task { @MainActor in
            self.dispatchModifier(code: code, event: gestureEvent, timestamp: timestamp)
        }
    }

    @MainActor
    private func dispatchModifier(
        code: UInt32, event: ModifierGesture.Event, timestamp: TimeInterval
    ) {
        for (id, spec) in modifierSpecs where event == .otherKeyDown || spec.keyCode == code {
            var gesture = modifierGestures[id] ?? ModifierGesture()
            let output = gesture.handle(event)
            modifierGestures[id] = gesture
            syncFastFilter()
            guard let output else { continue }
            Self.log.info("modifier id=\(id) \(String(describing: output), privacy: .public) t=\(timestamp, privacy: .public)")
            guard let handler = handlers[id] else { continue }
            switch output {
            case .press: handler.onPress(timestamp)
            case .release: handler.onRelease?(timestamp)
            case .chord: handler.onChord?()
            }
        }
    }

    /// A key another tap consumed still turns a held modifier-only key into a chord.
    @MainActor
    func noteChord() {
        dispatchModifier(code: 0, event: .otherKeyDown, timestamp: 0)
    }

    @MainActor
    private func dispatchHotKey(id: UInt32, released: Bool, timestamp: TimeInterval) {
        let was = keyDown[id] ?? false
        if released {
            guard was else { return }
            keyDown[id] = false
            handlers[id]?.onRelease?(timestamp)
        } else {
            guard !was else { return }
            keyDown[id] = true
            handlers[id]?.onPress(timestamp)
        }
    }

    private func installIfNeeded() {
        guard eventHandler == nil else { return }
        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return noErr }
                var hotKeyID = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID)
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                let kind = GetEventKind(event)
                let timestamp = TimeInterval(GetEventTime(event))
                Task { @MainActor in
                    manager.dispatchHotKey(
                        id: id,
                        released: kind == UInt32(kEventHotKeyReleased),
                        timestamp: timestamp)
                }
                return noErr
            },
            2,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler)
    }

    #if DEBUG
        /// Binds press/release handlers without Carbon or flagsChanged monitors.
        func bindForTesting(
            id: UInt32,
            keyCode: UInt32,
            modifiers: UInt32,
            onPress: @escaping @MainActor (TimeInterval) -> Void,
            onRelease: (@MainActor (TimeInterval) -> Void)?,
            onChord: (@MainActor () -> Void)? = nil
        ) {
            unregister(id: id)
            handlers[id] = Handler(onPress: onPress, onRelease: onRelease, onChord: onChord)
            testBoundIDs.insert(id)
            if HotkeyBinding.isModifierOnly(keyCode: keyCode, modifiers: modifiers) {
                modifierSpecs[id] = ModifierSpec(keyCode: keyCode)
                modifierGestures[id] = ModifierGesture()
                syncFastFilter()
                return
            }
            keyDown[id] = false
        }

        func handleModifierEventForTesting(_ event: NSEvent) {
            handleModifierEvent(event)
        }

        @MainActor
        func dispatchHotKeyForTesting(
            id: UInt32, released: Bool, timestamp: TimeInterval
        ) {
            dispatchHotKey(id: id, released: released, timestamp: timestamp)
        }
    #endif
}
