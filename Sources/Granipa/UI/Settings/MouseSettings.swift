import LogitechKit
import SwiftUI
import UniformTypeIdentifiers

struct MouseSettings: View {
    @Bindable private var service = LogitechService.shared
    /// Bundle identifier of the app being edited; nil edits every app.
    @State private var scope: String?
    @State private var highlighted: MousePart?
    @State private var accessibilityTrusted = PasteService.isTrusted

    var body: some View {
        SettingsScrollBody {
            device
            if service.config.enabled {
                buttons
                if usesRing { ring }
                pointer
                keyboard
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in accessibilityTrusted = PasteService.isTrusted }
    }

    private var status: String {
        if !service.config.enabled {
            return "MX Master 3S and MX Keys Mini over Bluetooth, without Logi Options+."
        }
        return service.devices.isEmpty
            ? "No supported device is ready." : service.devices.joined(separator: ", ") + " ready."
    }

    private var device: some View {
        SettingsGroup(
            "Logitech",
            footer: "Runs on this Mac only and never connects to the internet. Turning it off gives the buttons back to the device."
        ) {
            SettingsToggleRow(
                title: "Control Logitech devices", subtitle: status, isOn: $service.config.enabled)
            if service.config.enabled {
                if let rival = service.rival {
                    notice("\(rival) is running. Quit it first: only one app can control the mouse.")
                }
                if service.needsInputMonitoring {
                    notice("Grañipa needs Input Monitoring to talk to the device. It does not read what you type.")
                    permissionButton("Allow Input Monitoring…") { service.requestInputMonitoring() }
                }
                if !accessibilityTrusted {
                    notice("Buttons need the Accessibility permission to act in other apps.")
                    permissionButton("Allow Accessibility…") { PasteService.requestTrust() }
                }
            }
        }
    }

    private func notice(_ text: String) -> some View {
        SettingsNotice(text: text).padding(.horizontal, 16).padding(.bottom, 12)
    }

    private func permissionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 12, weight: .medium))
            .granipaSecondaryControl()
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
    }

    private var pointer: some View {
        SettingsGroup("Pointer and wheel") {
            SettingsRow(title: "Pointer speed", subtitle: "Sensor resolution in DPI.") {
                Menu {
                    Picker("Pointer speed", selection: $service.config.dpi) {
                        Text("Don’t change").tag(Int?.none)
                        ForEach(Self.speeds(including: service.config.dpi), id: \.self) {
                            Text(String($0)).tag(Int?.some($0))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    SettingsMenuLabel(title: service.config.dpi.map(String.init) ?? "Don’t change")
                }
                .neutralBorderlessMenu()
            }
            SettingsDivider()
            SettingsToggleRow(
                title: "Reverse wheel direction",
                subtitle: "Only this mouse. The trackpad keeps the direction set in macOS.",
                isOn: $service.config.invertScroll)
        }
    }

    static func speeds(including current: Int?) -> [Int] {
        Set([400, 800, 1000, 1200, 1600, 2000, 2400, 3200, 4000, 6000, 8000] + [current].compactMap(\.self))
            .sorted()
    }

    // MARK: Buttons

    private var buttons: some View {
        SettingsGroup(
            "Buttons",
            footer: "Click a part of the mouse to change it. Hold the gesture button and move the mouse to use its four directions."
        ) {
            SettingsRow(title: "Applies to", subtitle: "An app can have its own buttons.") {
                Menu {
                    Button("All apps") { scope = nil }
                    ForEach(service.config.apps.keys.sorted(), id: \.self) { id in
                        Button(Self.appName(id)) { scope = id }
                    }
                    Divider()
                    Button("Add app…", action: addApp)
                    if let scope {
                        Button("Remove \(Self.appName(scope))", role: .destructive) {
                            service.config.apps[scope] = nil
                            self.scope = nil
                        }
                    }
                } label: {
                    SettingsMenuLabel(title: scope.map(Self.appName) ?? "All apps")
                }
                .neutralBorderlessMenu()
            }
            SettingsDivider()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 0) {
                    diagram.padding(.horizontal, 14)
                    controlRows.frame(minWidth: 380)
                }
                controlRows
            }
            .padding(.vertical, 8)
        }
    }

    private var parts: [MousePart] {
        MousePart.allCases.filter { scope == nil || $0.controls.allSatisfy(\.canVaryByApp) }
    }

    private var diagram: some View {
        MouseDiagram(highlighted: $highlighted, parts: parts) { part in
            if part.controls.count == 1, let control = part.controls.first {
                picker(control).pickerStyle(.inline)
            } else {
                ForEach(part.controls, id: \.self) { picker($0).pickerStyle(.menu) }
            }
        }
    }

    private var controlRows: some View {
        VStack(spacing: 0) {
            ForEach(parts, id: \.self) { part in
                VStack(spacing: 0) {
                    ForEach(part.controls, id: \.self, content: row)
                }
                .background(
                    highlighted == part ? Theme.accentSoft : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                .onHover { inside in
                    if inside { highlighted = part } else if highlighted == part { highlighted = nil }
                }
            }
        }
        .padding(.trailing, 6)
    }

    private var keyboard: some View {
        SettingsGroup("MX Keys Mini") {
            ForEach(LogitechControl.keyboard, id: \.self) { control in
                if control != LogitechControl.keyboard.first { SettingsDivider() }
                actionPicker(control.title, control.choices, selection: binding(control, in: nil))
            }
        }
    }

    private func row(_ control: LogitechControl) -> some View {
        HStack {
            Text(control.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 12)
            actionMenu(control.title, binding(control, in: scope)) { picker(control) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func actionMenu(
        _ title: String, _ selection: Binding<LogitechAction?>, @ViewBuilder picker: () -> some View
    ) -> some View {
        let current = selection.wrappedValue?.title ?? "Same as all apps"
        return Menu { picker().pickerStyle(.inline).labelsHidden() } label: { SettingsMenuLabel(title: current) }
            .neutralBorderlessMenu()
            .fixedSize()
            .accessibilityLabel("\(title): \(current)")
    }

    private func picker(_ control: LogitechControl) -> some View {
        Picker(control.title, selection: binding(control, in: scope)) {
            if scope != nil { Text("Same as all apps").tag(LogitechAction?.none) }
            ForEach(control.choices, id: \.self) { Text($0.title).tag(LogitechAction?.some($0)) }
        }
    }

    private func actionPicker(
        _ title: String, _ choices: [LogitechAction], selection: Binding<LogitechAction?>
    ) -> some View {
        SettingsRow(title: title) {
            actionMenu(title, selection) {
                Picker(title, selection: selection) {
                    ForEach(choices, id: \.self) { Text($0.title).tag(LogitechAction?.some($0)) }
                }
            }
        }
    }

    private func binding(_ control: LogitechControl, in app: String?) -> Binding<LogitechAction?> {
        Binding {
            if let app { return service.config.apps[app]?[control] }
            return service.config.bindings[control] ?? control.choices.first
        } set: { action in
            if let app {
                service.config.apps[app, default: [:]][control] = action
            } else {
                service.config.bindings[control] = action
            }
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK, let id = panel.url.flatMap(Bundle.init(url:))?.bundleIdentifier
        else { return }
        if service.config.apps[id] == nil { service.config.apps[id] = [:] }
        scope = id
    }

    private static func appName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            .map { FileManager.default.displayName(atPath: $0.path) } ?? id
    }

    // MARK: Ring

    private static let positions = [
        "Top", "Top right", "Right", "Bottom right", "Bottom", "Bottom left", "Left", "Top left",
    ]

    private var usesRing: Bool { ([service.config.bindings] + service.config.apps.values).contains { $0.values.contains(.actionsRing) } }

    private var ring: some View {
        SettingsGroup("Actions ring", footer: "Opens around the pointer. Click a position to change it.") {
            ZStack {
                Ellipse().stroke(Theme.borderSubtle, lineWidth: 1).frame(width: 380, height: 210)
                Image(systemName: "cursorarrow").font(.system(size: 18)).foregroundStyle(Theme.textTertiary)
                ForEach(Self.positions.indices, id: \.self) { index in
                    let angle = Double(index) / Double(Self.positions.count) * 2 * .pi
                    ringSlot(index).offset(x: sin(angle) * 190, y: -cos(angle) * 105)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 280)
        }
    }

    private func ringSlot(_ index: Int) -> some View {
        let action = slot(index).wrappedValue ?? .nothing
        return Menu {
            Picker(Self.positions[index], selection: slot(index)) {
                ForEach(LogitechAction.ringChoices, id: \.self) { Text($0.title).tag(LogitechAction?.some($0)) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(
                action == .nothing ? "Add" : action.title,
                systemImage: action == .nothing ? "plus" : action.systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(action == .nothing ? Theme.textSecondary : Theme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Theme.cardElevated, in: Capsule())
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .accessibilityLabel("\(Self.positions[index]): \(action.title)")
    }

    private func slot(_ index: Int) -> Binding<LogitechAction?> {
        Binding {
            let ring = service.config.ring
            return index < ring.count ? ring[index] : .nothing
        } set: { action in
            var ring = service.config.ring
            while ring.count <= index { ring.append(.nothing) }
            ring[index] = action ?? .nothing
            service.config.ring = ring
        }
    }
}

extension LogitechControl {
    var title: String {
        switch self {
        case .back: "Back button"
        case .forward: "Forward button"
        case .wheelButton: "Button behind the wheel"
        case .thumbWheel: "Thumb wheel"
        case .gestureClick: "Gesture button"
        case .gestureUp: "Hold and move up"
        case .gestureDown: "Hold and move down"
        case .gestureLeft: "Hold and move left"
        case .gestureRight: "Hold and move right"
        case .emojiKey: "Emoji key"
        case .screenCaptureKey: "Screen capture key"
        }
    }

    /// The device decides per control, not per app, so a control taken over for
    /// one app needs its usual effect reproduced in the rest. That is only
    /// possible for some of them.
    var canVaryByApp: Bool {
        switch self {
        case .wheelButton, .emojiKey, .screenCaptureKey: false
        default: true
        }
    }

    /// The first one is what the control does when nothing was chosen.
    var choices: [LogitechAction] {
        switch self {
        case .thumbWheel: [.native, .switchTabs, .nothing]
        case .gestureClick, .gestureUp, .gestureDown, .gestureLeft, .gestureRight:
            LogitechAction.buttonChoices
        default: [.native] + LogitechAction.buttonChoices
        }
    }
}

extension LogitechAction {
    static let buttonChoices: [Self] = [.nothing] + allCases.filter {
        ![.native, .nothing, .switchTabs].contains($0)
    }
    static let ringChoices = buttonChoices.filter { $0 != .actionsRing }
}
