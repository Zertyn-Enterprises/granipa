import LogitechKit
import Testing

@testable import Granipa

@MainActor
@Suite struct MouseSettingsTests {
    @Test func everyDefaultCanBeChosenInSettings() {
        let config = LogitechConfig()
        for (control, action) in config.bindings {
            #expect(control.choices.contains(action))
        }
        #expect(config.ring.allSatisfy(LogitechAction.ringChoices.contains))
        #expect(!config.enabled)
    }

    @Test func tabSwitchingIsOnlyForTheThumbWheel() {
        for control in LogitechControl.allCases {
            #expect(control.choices.contains(.switchTabs) == (control == .thumbWheel))
        }
    }

    @Test func ringStartsAtTheTopAndGoesClockwise() {
        let top = ActionsRingView.offset(0)
        #expect(abs(top.width) < 0.001 && top.height < 0)
        let right = ActionsRingView.offset(2)
        #expect(right.width > 0 && abs(right.height) < 0.001)
    }

    @Test func aCustomSpeedStaysSelectable() {
        #expect(MouseSettings.speeds(including: 1750).contains(1750))
        #expect(MouseSettings.speeds(including: nil) == MouseSettings.speeds(including: 1600))
    }
}
