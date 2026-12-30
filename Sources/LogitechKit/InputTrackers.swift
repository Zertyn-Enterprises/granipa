import Foundation

/// Turns movement with the gesture button held into swipes: one per stroke.
struct GestureTracker {
    enum Direction: Equatable { case up, down, left, right }

    private static let threshold = 50
    /// Enough travel to be a flick even before `minimumHold`.
    private static let flick = 300
    private static let minimumHold: TimeInterval = 0.16
    private static let pause: TimeInterval = 0.25
    /// The hand springs back when it stops, which must not undo the swipe.
    /// Logi Options+ leaves the same time between two actions.
    private static let cooldown: TimeInterval = 0.4

    private var pressedAt: TimeInterval?
    private var movedAt: TimeInterval = 0
    private var swipedAt: TimeInterval = -.infinity
    private var x = 0
    private var y = 0
    private var last: Direction?
    private var swiped = false

    mutating func press(at time: TimeInterval) {
        self = GestureTracker()
        pressedAt = time
        movedAt = time
    }

    /// True when the button was released without swiping: a click.
    mutating func release() -> Bool {
        defer { pressedAt = nil }
        return pressedAt != nil && !swiped
    }

    mutating func move(_ dx: Int, _ dy: Int, at time: TimeInterval) -> Direction? {
        guard let pressedAt else { return nil }
        if time - movedAt >= Self.pause {
            // A rest ends the stroke, so the next one may repeat the direction.
            if x * dx + y * dy < 0 { (x, y) = (0, 0) }
            last = nil
        }
        movedAt = time
        guard time - swipedAt >= Self.cooldown else { return nil }

        // Still the stroke that already counted.
        if let last, Self.direction(dx, dy, from: 1) == last {
            (x, y) = (0, 0)
            return nil
        }
        x += dx
        y += dy
        let needed = time - pressedAt >= Self.minimumHold ? Self.threshold : Self.flick
        guard let direction = Self.direction(x, y, from: needed) else { return nil }
        (x, y) = (0, 0)
        guard direction != last else { return nil }
        last = direction
        swiped = true
        swipedAt = time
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
