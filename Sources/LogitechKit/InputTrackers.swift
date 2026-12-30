import Foundation

/// Turns movement with the gesture button held into one swipe per press.
/// Bringing the hand back with the button still down looks just like a swipe
/// the other way, so nothing after the first one counts until it is released.
struct GestureTracker {
    enum Direction: Equatable { case up, down, left, right }

    /// About 2 mm at 1600 DPI: more than the nudge of pressing the button.
    private static let threshold = 150
    /// Enough travel to be a flick even before `minimumHold`.
    private static let flick = 300
    private static let minimumHold: TimeInterval = 0.16

    private var pressedAt: TimeInterval?
    private var x = 0
    private var y = 0
    private var swiped = false

    mutating func press(at time: TimeInterval) {
        self = GestureTracker()
        pressedAt = time
    }

    /// True when the button was released without swiping: a click.
    mutating func release() -> Bool {
        defer { pressedAt = nil }
        return pressedAt != nil && !swiped
    }

    mutating func move(_ dx: Int, _ dy: Int, at time: TimeInterval) -> Direction? {
        guard let pressedAt, !swiped else { return nil }
        x += dx
        y += dy
        let needed = time - pressedAt >= Self.minimumHold ? Self.threshold : Self.flick
        guard let direction = Self.direction(x, y, from: needed) else { return nil }
        swiped = true
        return direction
    }

    private static func direction(_ x: Int, _ y: Int, from threshold: Int) -> Direction? {
        guard max(abs(x), abs(y)) >= threshold else { return nil }
        if abs(x) > abs(y) {
            return isStraight(abs(x), y) ? (x > 0 ? .right : .left) : nil
        }
        return isStraight(abs(y), x) ? (y > 0 ? .down : .up) : nil
    }

    private static func isStraight(_ along: Int, _ across: Int) -> Bool {
        abs(across) <= max(40, along * 35 / 100)
    }
}

/// Turns thumb wheel rotation into single steps, one per deliberate flick.
struct ThumbWheelTracker {
    private static let threshold = 14
    private static let decay: TimeInterval = 0.3
    private static let cooldown: TimeInterval = 0.2

    private var progress = 0
    private var movedAt: TimeInterval = -.infinity
    private var firedAt: TimeInterval = -.infinity
    private var firedForward: Bool?

    /// Positive rotation is towards the front. Returns the direction to step.
    mutating func rotate(_ rotation: Int, at time: TimeInterval) -> Int? {
        guard rotation != 0 else { return nil }
        let forward = rotation > 0
        if time - movedAt > Self.decay || (progress > 0) != forward { progress = 0 }
        movedAt = time
        if firedForward == forward, time - firedAt < Self.cooldown { return nil }
        progress += rotation
        guard abs(progress) >= Self.threshold else { return nil }
        progress = 0
        firedAt = time
        firedForward = forward
        return forward ? 1 : -1
    }
}
