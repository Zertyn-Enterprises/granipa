import AppKit
import SwiftUI

@MainActor
final class DictationOverlayController {
    static let shared = DictationOverlayController()
    // Extra horizontal & bottom room so the card's drop shadow never clips.
    private static let panelSize = NSSize(width: 488, height: 184)
    private var panel: NSPanel?
    private weak var controller: DictationController?
    /// `NSWindow.contentView` starts as a default empty `NSView` (never `nil`),
    /// so track whether our `NSHostingView` is currently mounted explicitly.
    private(set) var isHosted = false

    func attach(_ controller: DictationController) {
        DictationSessionClock.shared.beginObserving()
        self.controller = controller
        if panel != nil { return }

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.panel = panel
    }

    func setVisible(_ visible: Bool) {
        guard let panel else { return }
        if visible {
            if !isHosted, let controller {
                let host = NSHostingView(
                    rootView: AnyView(DictationOverlayView().environment(controller)))
                host.frame = NSRect(origin: .zero, size: Self.panelSize)
                panel.contentView = host
                panel.setContentSize(Self.panelSize)
                isHosted = true
            }
            PanelMotion.appear(panel, at: origin(for: panel))
        } else if panel.isVisible {
            PanelMotion.disappear(panel) { [weak self, weak panel] in
                guard let self, let panel else { return }
                panel.contentView = nil
                self.isHosted = false
            }
        } else if isHosted {
            panel.contentView = nil
            isHosted = false
        }
    }

    func setClickThrough(_ through: Bool) {
        panel?.ignoresMouseEvents = through
    }

    private func origin(for panel: NSPanel) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
        guard let screen else { return panel.frame.origin }
        let size = panel.frame.size
        let x = screen.visibleFrame.midX - size.width / 2
        let y = screen.visibleFrame.minY + 150
        return NSPoint(x: x, y: y)
    }
}
