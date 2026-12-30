import Foundation

/// Turns movement with the gesture button held into swipes.
/// Distances are the ones OpenLogi tuned against Logi Options+.
struct GestureTracker {
    enum Direction: Equatable { case up, down, left, right }
    struct Swipe: Equatable {
        var direction: Direction
        /// The same stroke went on far enough to count again.
        var isRepeat: Bool
    }

    private static let threshold = 50
    private static let repeatDistance = 600
    private static let minimumHold: TimeInterval = 0.16
    private static let pause: TimeInterval = 0.25

    private var pressedAt: TimeInterval?
    private var movedAt: TimeInterval = 0
    private var x = 0
    private var y = 0
    private var last: Direction?
    private var travelled = 0
    private var drift = 0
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

    mutating func move(_ dx: Int, _ dy: Int, at time: TimeInterval) -> Swipe? {
        guard let pressedAt else { return nil }
        if time - movedAt >= Self.pause {
            // A rest ends the stroke, so the next one may repeat the direction.
            if x * dx + y * dy < 0 { (x, y) = (0, 0) }
            last = nil
        }
        movedAt = time

        if let last {
            let (along, across) = Self.components(last, dx, dy)
            travelled += along
            drift += across
            if travelled <= 0 { (travelled, drift) = (0, 0) }
            if travelled >= Self.repeatDistance, Self.isStraight(travelled, drift) {
                travelled -= Self.repeatDistance
                drift = 0
                return Swipe(direction: last, isRepeat: true)
            }
            if along > abs(across) {
                (x, y) = (0, 0)
                return nil
            }
        }

        x += dx
        y += dy
        guard time - pressedAt >= Self.minimumHold, let direction = Self.direction(x, y) else {
            return nil
        }
        (x, y, travelled, drift) = (0, 0, 0, 0)
        guard direction != last else { return nil }
        last = direction
        swiped = true
        return Swipe(direction: direction, isRepeat: false)
    }

    private static func direction(_ x: Int, _ y: Int) -> Direction? {
        guard max(abs(x), abs(y)) >= threshold else { return nil }
        if abs(x) > abs(y) {
            return isStraight(abs(x), y) ? (x > 0 ? .right : .left) : nil
        }
        return isStraight(abs(y), x) ? (y > 0 ? .down : .up) : nil
    }

    private static func isStraight(_ along: Int, _ across: Int) -> Bool {
        abs(across) <= max(40, along * 35 / 100)
    }

    private static func components(_ direction: Direction, _ dx: Int, _ dy: Int) -> (Int, Int) {
        switch direction {
        case .right: (dx, dy)
        case .left: (-dx, dy)
        case .down: (dy, dx)
        case .up: (-dy, dx)
        }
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
