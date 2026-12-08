import SwiftUI

@MainActor
final class DictationOverlayController {
    static let shared = DictationOverlayController()
    // Extra horizontal & bottom room so the card's drop shadow never clips.
    private let host = StatusOverlayHost(
        size: NSSize(width: 488, height: 184), bottomMargin: 150)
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
