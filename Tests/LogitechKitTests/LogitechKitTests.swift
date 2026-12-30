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
    private static let all = Set(GestureTracker.Direction.allCases)

    private func pressed(_ directions: Set<GestureTracker.Direction> = all) -> GestureTracker {
        var tracker = GestureTracker()
        tracker.press(at: 0, directions: directions)
        _ = tracker.move(0, 0, at: 0.01)
        return tracker
    }

    @Test func pressingWithATremorIsAClick() {
        var tracker = pressed()
        #expect(tracker.move(30, -40, at: 0.3) == nil)
        let release = tracker.release()
        #expect(release == .click)
    }

    @Test func swipesInEveryDirectionAndIsNotAlsoAClick() {
        for (x, y, expected) in [
            (160, 0, GestureTracker.Direction.right), (-160, 0, .left), (0, 160, .down), (0, -160, .up),
        ] {
            var tracker = pressed()
            #expect(tracker.move(x, y, at: 0.2) == expected)
            let release = tracker.release()
            #expect(release == .nothing)
        }
    }

    @Test func aShortOrQuickSwipeIsNeverAClick() {
        var short = pressed()
        #expect(short.move(-90, 20, at: 0.3) == nil)
        let shortRelease = short.release()
        #expect(shortRelease == .swipe(.left))
        var quick = pressed()
        #expect(quick.move(200, 30, at: 0.05) == nil)
        let quickRelease = quick.release()
        #expect(quickRelease == .swipe(.right))
    }

    @Test func leaningTowardsAnUnusedDirectionKeepsTheSwipe() {
        var tracker = pressed([.left, .right])
        #expect(tracker.move(-140, 190, at: 0.2) == .left)
    }

    @Test func anUnusedDirectionDoesNothing() {
        var tracker = pressed([.left, .right])
        #expect(tracker.move(40, 500, at: 0.2) == nil)
        let release = tracker.release()
        #expect(release == .nothing)
    }

    @Test func bringingTheHandBackDoesNothingUntilRelease() {
        var tracker = pressed()
        #expect(tracker.move(-160, 0, at: 0.2) == .left)
        #expect(tracker.move(400, 0, at: 0.9) == nil)
        let release = tracker.release()
        #expect(release == .nothing)
        tracker.press(at: 1.6, directions: Self.all)
        #expect(tracker.move(-900, 0, at: 1.61) == nil)
        #expect(tracker.move(160, 0, at: 1.8) == .right)
    }

    @Test func theNudgeOfPressingDoesNotChooseTheDirection() {
        var tracker = pressed()
        #expect(tracker.move(70, 0, at: 0.2) == nil)
        #expect(tracker.move(-240, 0, at: 0.3) == .left)
    }

    /// Recorded on an MX Master 3S: the hand went left, the first report right.
    @Test func movementFromBeforeThePressIsLeftOut() {
        var tracker = GestureTracker()
        tracker.press(at: 0, directions: [.left, .right])
        #expect(tracker.move(2061, 102, at: 0.014) == nil)
        #expect(tracker.move(-160, -12, at: 0.04) == nil)
        #expect(tracker.move(-90, -5, at: 0.06) == .left)
    }

    @Test func movementWithoutTheButtonIsIgnored() {
        var tracker = GestureTracker()
        #expect(tracker.move(500, 0, at: 1) == nil)
        let release = tracker.release()
        #expect(release == .nothing)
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
