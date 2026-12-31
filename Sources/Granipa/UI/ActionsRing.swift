import AppKit
import LogitechKit
import SwiftUI

/// Shortcuts around the pointer. It never takes the keyboard, so the action
/// lands in the app the person was using.
@MainActor
final class ActionsRingController {
    static let shared = ActionsRingController()

    private var panel: NSPanel?
    private var monitor: Any?

    func show(_ actions: [LogitechAction]) {
        close()
        guard !actions.isEmpty else { return }
        let size = ActionsRingView.size
        let mouse = NSEvent.mouseLocation
        var origin = NSPoint(x: mouse.x - size / 2, y: mouse.y - size / 2)
        if let area = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })?.visibleFrame {
            origin.x = min(max(origin.x, area.minX), area.maxX - size)
            origin.y = min(max(origin.y, area.minY), area.maxY - size)
        }
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: size, height: size)),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = FirstClickHostingView(
            rootView: ActionsRingView(actions: actions) { [weak self] action in
                self?.close()
                if let action { LogitechService.shared.perform(action) }
            })
        panel.orderFrontRegardless()
        self.panel = panel
        // Clicking elsewhere or typing dismisses it, as with a menu.
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel?.close()
        panel = nil
    }
}

private final class FirstClickHostingView: NSHostingView<ActionsRingView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct ActionsRingView: View {
    static let size: CGFloat = 260
    private static let button: CGFloat = 56
    private static let slots = 8

    let actions: [LogitechAction]
    /// nil when it is dismissed without choosing.
    let onChoose: (LogitechAction?) -> Void
    @State private var hovered: Int?

    var body: some View {
        ZStack {
            // Catches clicks between the buttons.
            Circle().fill(.black.opacity(0.001)).onTapGesture { onChoose(nil) }
            Text(hovered.map { actions[$0].title } ?? "")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.card.opacity(hovered == nil ? 0 : 1), in: Capsule())
                .allowsHitTesting(false)
            ForEach(Array(actions.prefix(Self.slots).enumerated()), id: \.offset) { index, action in
                if action != .nothing {
                    slot(index, action).offset(Self.offset(index))
                }
            }
        }
        .frame(width: Self.size, height: Self.size)
    }

    private func slot(_ index: Int, _ action: LogitechAction) -> some View {
        Button { onChoose(action) } label: {
            Image(systemName: action.systemImage)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: Self.button, height: Self.button)
                .background(hovered == index ? Theme.cardElevated : Theme.card, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(hovered == index ? 0.35 : 0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = index } else if hovered == index { hovered = nil }
        }
        .accessibilityLabel(action.title)
    }

    /// Clockwise from the top.
    static func offset(_ index: Int) -> CGSize {
        let angle = Double(index) / Double(slots) * 2 * .pi
        let radius = (size - button) / 2
        return CGSize(width: sin(angle) * radius, height: -cos(angle) * radius)
    }
}

extension LogitechAction {
    var title: String {
        switch self {
        case .native: "Default"
        case .nothing: "Nothing"
        case .back: "Back"
        case .forward: "Forward"
        case .missionControl: "Mission Control"
        case .appExpose: "App Exposé"
        case .showDesktop: "Show desktop"
        case .previousDesktop: "Previous desktop"
        case .nextDesktop: "Next desktop"
        case .captureRegion: "Copy screen area"
        case .actionsRing: "Actions ring"
        case .calculator: "Calculator"
        case .cut: "Cut"
        case .copy: "Copy"
        case .paste: "Paste"
        case .undo: "Undo"
        case .redo: "Redo"
        case .switchTabs: "Switch tabs"
        }
    }

    var systemImage: String {
        switch self {
        case .native, .nothing: "circle"
        case .back: "chevron.left"
        case .forward: "chevron.right"
        case .missionControl: "rectangle.3.group"
        case .appExpose: "macwindow.on.rectangle"
        case .showDesktop: "menubar.dock.rectangle"
        case .previousDesktop: "arrow.left.square"
        case .nextDesktop: "arrow.right.square"
        case .captureRegion: "rectangle.dashed"
        case .actionsRing: "circle.grid.cross"
        case .calculator: "plus.forwardslash.minus"
        case .cut: "scissors"
        case .copy: "doc.on.doc"
        case .paste: "doc.on.clipboard"
        case .undo: "arrow.uturn.backward"
        case .redo: "arrow.uturn.forward"
        case .switchTabs: "rectangle.on.rectangle"
        }
    }
}
