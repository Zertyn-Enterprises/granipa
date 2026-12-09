import SwiftUI

@MainActor
enum ClipboardPanelController {
    static let shared = FloatingPanelController(
        size: NSSize(width: 820, height: 480),
        yOffset: 190
    ) { appState, close in
        AnyView(ClipboardHistoryView(onClose: close).environment(appState))
    }
}
