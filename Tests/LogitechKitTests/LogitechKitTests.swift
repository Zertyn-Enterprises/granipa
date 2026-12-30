import Foundation
import Testing

@testable import LogitechKit

@Suite struct HIDPPTests {
    @Test func requestsAreFullLengthAndCarryOurMark() {
        let bytes = HIDPP.request(.init(feature: 9, function: 3), [0x00, 0xC3, 0x33])
        #expect(bytes.count == 20)
        #expect(bytes.prefix(7) == [0x11, 0xFF, 9, 0x3B, 0x00, 0xC3, 0x33])
    }

    @Test func parseTellsRepliesEventsAndOtherProgramsApart() {
        func report(_ start: [UInt8]) -> [UInt8] {
            start + [UInt8](repeating: 0, count: 20 - start.count)
        }
        let call = HIDPP.Call(feature: 9, function: 3)
        guard case .reply(call, let payload) = HIDPP.parse(report([0x11, 0xFF, 9, 0x3B, 7])) else {
            Issue.record("our reply was not recognised")
            return
        }
        #expect(payload.count == 16 && payload[0] == 7)
        #expect(HIDPP.parse(report([0x11, 0xFF, 9, 0x31])) == nil)
        #expect(HIDPP.parse(report([0x11, 0xFF, 0xFF, 9, 0x3B, 5])) == .failure(call))
        guard case .event = HIDPP.parse(report([0x11, 0xFF, 9, 0x10])) else {
            Issue.record("the event was not recognised")
            return
        }
        #expect(HIDPP.parse([0x11, 0xFF]) == nil)
        #expect(HIDPP.parse([UInt8](repeating: 1, count: 20)) == nil)
    }

    @Test func controlReportingSetsOnlyWhatItMeansTo() {
        #expect(HIDPP.controlReporting(0x00C3, diverted: true, movement: true) == [0, 0xC3, 0x33])
        #expect(HIDPP.controlReporting(0x00C3, diverted: false, movement: true) == [0, 0xC3, 0x22])
        #expect(HIDPP.controlReporting(0x0053, diverted: true, movement: false) == [0, 0x53, 0x03])
    }

    @Test func decodesPressedControlsAndSignedMovement() {
        let payload: [UInt8] = [0x00, 0xC3, 0x01, 0x08, 0, 0, 0, 0] + [UInt8](repeating: 0, count: 8)
        #expect(HIDPP.pressedControls(payload) == [0xC3, 0x108])
        #expect(HIDPP.int16([0xFF, 0xFE], 0) == -2)
    }
}

@Suite struct GestureTrackerTests {
    @Test func releasingWithoutMovingIsAClick() {
        var tracker = GestureTracker()
        tracker.press(at: 0)
        #expect(tracker.move(3, -4, at: 0.3) == nil)
        let clicked = tracker.release()
        #expect(clicked)
    }

    @Test func swipesInEveryDirectionAndIsNotAlsoAClick() {
        for (x, y, expected) in [
            (160, 0, GestureTracker.Direction.right), (-160, 0, .left), (0, 160, .down), (0, -160, .up),
        ] {
            var tracker = GestureTracker()
            tracker.press(at: 0)
            #expect(tracker.move(x, y, at: 0.2) == expected)
            let clicked = tracker.release()
            #expect(!clicked)
        }
    }

    @Test func aQuickClickWhileTheMouseMovesDoesNotSwipe() {
        var tracker = GestureTracker()
        tracker.press(at: 0)
        #expect(tracker.move(200, 0, at: 0.05) == nil)
        let clicked = tracker.release()
        #expect(clicked)
    }

    @Test func diagonalsDoNotSwipe() {
        var tracker = GestureTracker()
        tracker.press(at: 0)
        #expect(tracker.move(160, 150, at: 0.2) == nil)
    }

    @Test func aLongStrokeCountsOnce() {
        var tracker = GestureTracker()
        tracker.press(at: 0)
        var swipes = 0
        for step in 0..<80 where tracker.move(-40, 2, at: 0.2 + Double(step) * 0.01) != nil { swipes += 1 }
        #expect(swipes == 1)
    }

    @Test func bringingTheHandBackDoesNothingUntilRelease() {
        var tracker = GestureTracker()
        tracker.press(at: 0)
        #expect(tracker.move(-160, 0, at: 0.2) == .left)
        #expect(tracker.move(400, 0, at: 0.9) == nil)
        #expect(tracker.move(-400, 0, at: 1.5) == nil)
        let clicked = tracker.release()
        #expect(!clicked)
        tracker.press(at: 1.6)
        #expect(tracker.move(160, 0, at: 1.8) == .right)
    }

    @Test func theNudgeOfPressingDoesNotChooseTheDirection() {
        var tracker = GestureTracker()
        tracker.press(at: 0)
        #expect(tracker.move(70, 0, at: 0.2) == nil)
        #expect(tracker.move(-240, 0, at: 0.3) == .left)
    }

    @Test func aFastFlickIsASwipeNotAClick() {
        var tracker = GestureTracker()
        tracker.press(at: 0)
        #expect(tracker.move(-320, 10, at: 0.08) == .left)
        let clicked = tracker.release()
        #expect(!clicked)
    }

    @Test func movementWithoutTheButtonIsIgnored() {
        var tracker = GestureTracker()
        #expect(tracker.move(500, 0, at: 1) == nil)
        let clicked = tracker.release()
        #expect(!clicked)
    }
}

@Suite struct ThumbWheelTrackerTests {
    @Test func oneFlickIsOneStep() {
        var tracker = ThumbWheelTracker()
        #expect(tracker.rotate(8, at: 0) == nil)
        #expect(tracker.rotate(8, at: 0.05) == 1)
        #expect(tracker.rotate(40, at: 0.1) == nil)
        #expect(tracker.rotate(20, at: 0.4) == 1)
    }

    @Test func turningBackStepsStraightAway() {
        var tracker = ThumbWheelTracker()
        #expect(tracker.rotate(20, at: 0) == 1)
        #expect(tracker.rotate(-20, at: 0.05) == -1)
    }

    @Test func slowNudgesDoNotAddUp() {
        var tracker = ThumbWheelTracker()
        #expect(tracker.rotate(10, at: 0) == nil)
        #expect(tracker.rotate(10, at: 1) == nil)
    }
}

@Suite struct LogitechConfigTests {
    @Test func appsOverrideOnlyWhatTheyChange() {
        var config = LogitechConfig()
        config.bindings = [.back: .back, .wheelButton: .captureRegion]
        config.apps = ["com.example": [.back: .nextDesktop, .forward: .previousDesktop]]
        #expect(config.action(for: .back, app: "com.example") == .nextDesktop)
        #expect(config.action(for: .wheelButton, app: "com.example") == .captureRegion)
        #expect(config.action(for: .back, app: "other") == .back)
        #expect(config.action(for: .forward, app: nil) == .native)
        #expect(config.takesOver(.forward))
        #expect(!config.takesOver(.emojiKey))
    }

    @Test func messagesSurviveTheTripBetweenProcesses() throws {
        var config = LogitechConfig()
        config.apps = ["com.example": [.gestureUp: .actionsRing]]
        let line = try JSONEncoder().encode(LogitechCommand.configure(config))
        #expect(!line.contains(0x0A))
        guard case .configure(let received) = try JSONDecoder().decode(LogitechCommand.self, from: line)
        else {
            Issue.record("wrong command")
            return
        }
        #expect(received == config)
    }

    @Test func linesAreRebuiltFromAnyChunks() {
        var buffer = LineBuffer()
        #expect(buffer.append(Data("ab".utf8)).isEmpty)
        #expect(buffer.append(Data("c\nde\nf".utf8)) == [Data("abc".utf8), Data("de".utf8)])
        #expect(buffer.append(Data("\n".utf8)) == [Data("f".utf8)])
    }
}
