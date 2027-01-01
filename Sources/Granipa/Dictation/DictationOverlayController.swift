import SwiftUI

@MainActor
final class DictationOverlayController {
    static let shared = DictationOverlayController()
    // Keep the old card position without the surrounding shadow or invisible hit area.
    private let host = StatusOverlayHost(
        size: DictationOverlayView.size, bottomMargin: 188)
    private weak var controller: DictationController?

    var isHosted: Bool { host.isHosted }

    func attach(_ controller: DictationController) {
        DictationSessionClock.shared.beginObserving()
        self.controller = controller
        host.ensurePanel(initialAlpha: 0)
    }

    func setVisible(_ visible: Bool) {
        if visible {
            host.show {
                controller.map { AnyView(DictationOverlayView().environment($0)) }
            }
        } else {
            host.hide()
        }
    }

    func setClickThrough(_ through: Bool) {
        host.panel?.ignoresMouseEvents = through
    }
}
