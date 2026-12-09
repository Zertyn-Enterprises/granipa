import Observation
import SwiftUI

@MainActor
@Observable
final class CaptionsOverlayController {
    static let shared = CaptionsOverlayController()
    // Room for 640pt card + drop shadow clearance without dynamic fittingSize passes.
    @ObservationIgnored private let host = StatusOverlayHost(
        size: NSSize(width: 688, height: 212), bottomMargin: 28)
    @ObservationIgnored private weak var appState: AppState?
    private(set) var dismissedThisRecording = false

    func attach(appState: AppState) {
        self.appState = appState
        host.ensurePanel(ignoresMouseEvents: true)
    }

    func resetDismissed() { dismissedThisRecording = false }

    func hideTemporarily() {
        dismissedThisRecording = true
        host.hide()
    }

    func setVisible(_ visible: Bool) {
        let show = MeetingASRPolicy.shouldShowCaptionsOverlay(
            requested: visible,
            dismissed: dismissedThisRecording,
            hasLiveCoordinator: appState?.transcription != nil)
        if show {
            host.show {
                appState.map { AnyView(CaptionsOverlayView().environment($0)) }
            }
        } else if host.panel?.isVisible == true || host.isHosted {
            host.hide()
        }
    }
}
