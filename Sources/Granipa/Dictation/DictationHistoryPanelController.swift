import SwiftUI

@MainActor
enum DictationHistoryPanelController {
    static let shared = FloatingPanelController(
        size: NSSize(width: 580, height: 640),
        yOffset: 280
    ) { appState, close in
        AnyView(DictationHistoryView(onClose: close).environment(appState))
    }
}
