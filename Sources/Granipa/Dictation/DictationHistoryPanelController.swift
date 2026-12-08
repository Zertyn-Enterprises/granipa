import AppKit
import SwiftUI

private final class HistoryKeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class DictationHistoryPanelController: NSObject, NSWindowDelegate {
    static let shared = DictationHistoryPanelController()
    private var panel: HistoryKeyablePanel?
    private weak var appState: AppState?
    private var isHiding = false

    func configure(appState: AppState) {
        self.appState = appState
    }

    func toggle() {
        if panel?.isVisible == true, !isHiding {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard let appState else { return }
        isHiding = false
        let content = DictationHistoryView(onClose: { [weak self] completion in
            self?.hide(then: completion)
        })
            .environment(appState)
        let host = NSHostingView(rootView: AnyView(content))

        let panel: HistoryKeyablePanel
        if let existing = self.panel {
            panel = existing
            panel.contentView = host
        } else {
            panel = HistoryKeyablePanel(
                contentRect: NSRect(x: 0, y: 0, width: 580, height: 640),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false)
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.delegate = self
            panel.contentView = host
            self.panel = panel
        }

        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            PanelMotion.appear(
                panel,
                at: NSPoint(x: frame.midX - 290, y: frame.midY - 280),
                makeKey: true)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func hide(then completion: (@MainActor @Sendable () -> Void)? = nil) {
        guard let panel, panel.isVisible, !isHiding else {
            if !isHiding { panel?.contentView = nil }
            completion?()
            return
        }
        isHiding = true
        PanelMotion.disappear(panel) { [weak self, weak panel] in
            self?.isHiding = false
            panel?.contentView = nil
            completion?()
        }
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor in
            guard !self.isHiding else { return }
            self.hide()
        }
    }
}
