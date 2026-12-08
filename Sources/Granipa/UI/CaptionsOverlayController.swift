import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class CaptionsOverlayController {
    static let shared = CaptionsOverlayController()
    // Fixed bounding box with room for the drop shadow (card width 640 + 24 pt
    // horizontal margin and 30 pt bottom shadow clearance) so no fittingSize
    // layout pass runs while captions update.
    private static let panelSize = NSSize(width: 688, height: 212)
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private weak var appState: AppState?
    /// `NSPanel.contentView` starts as a default empty `NSView` (never `nil`).
    @ObservationIgnored private var isHosted = false
    private(set) var dismissedThisRecording = false

    func attach(appState: AppState) {
        self.appState = appState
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
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.panel = panel
    }

    func resetDismissed() {
        dismissedThisRecording = false
    }

    func hideTemporarily() {
        dismissedThisRecording = true
        hidePanel()
    }

    func setVisible(_ visible: Bool) {
        let show = MeetingASRPolicy.shouldShowCaptionsOverlay(
            requested: visible,
            dismissed: dismissedThisRecording,
            hasLiveCoordinator: appState?.transcription != nil)
        guard let panel else { return }
        if show {
            if !isHosted, let appState {
                let host = NSHostingView(
                    rootView: AnyView(CaptionsOverlayView().environment(appState)))
                host.frame = NSRect(origin: .zero, size: Self.panelSize)
                panel.contentView = host
                panel.setContentSize(Self.panelSize)
                isHosted = true
            }
            PanelMotion.appear(panel, at: origin(for: panel))
        } else if panel.isVisible || isHosted {
            hidePanel()
        }
    }

    private func hidePanel() {
        guard let panel else { return }
        if panel.isVisible {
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

    private func origin(for panel: NSPanel) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
        guard let screen else { return panel.frame.origin }
        let size = panel.frame.size
        let x = screen.visibleFrame.midX - size.width / 2
        let y = screen.visibleFrame.minY + 28
        return NSPoint(x: x, y: y)
    }
}
