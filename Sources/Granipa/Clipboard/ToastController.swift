import AppKit
import SwiftUI

@MainActor
final class ToastController {
    static let shared = ToastController()
    private var panel: NSPanel?

    enum ToastStyle {
        case success
        case warning

        var color: Color {
            switch self {
            case .success: Theme.statusDone
            case .warning: Theme.statusFailed
            }
        }
    }

    // Top-center: the bottom strip belongs to the dictation and captions overlays.
    func show(_ message: String, style: ToastStyle = .success) {
        if let previous = panel {
            PanelMotion.forget(previous)
            previous.orderOut(nil)
        }

        let host = NSHostingView(rootView: ToastView(message: message, style: style))
        let size = host.fittingSize
        // Measure once, then disable ongoing window extrema constraint passes during `PanelMotion`.
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        let toast = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        toast.level = .statusBar
        toast.isOpaque = false
        toast.backgroundColor = .clear
        toast.hasShadow = true
        toast.ignoresMouseEvents = true
        toast.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        toast.contentView = host
        if let screen = NSScreen.main {
            let x = screen.visibleFrame.midX - size.width / 2
            let y = screen.visibleFrame.maxY - size.height - 60
            PanelMotion.appear(toast, at: NSPoint(x: x, y: y))
        } else {
            toast.orderFrontRegardless()
        }
        panel = toast

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(style == .warning ? 2.4 : 1.8))
            guard let self, self.panel === toast else { return }
            PanelMotion.disappear(toast) {
                if self.panel === toast { self.panel = nil }
            }
        }
    }
}

private struct ToastView: View {
    let message: String
    let style: ToastController.ToastStyle

    private var iconName: String {
        switch style {
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(style.color)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        .background(Theme.card.opacity(0.72), in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .stroke(style.color.opacity(0.32), lineWidth: 1))
        .preferredColorScheme(.dark)
        .padding(6)
    }
}
