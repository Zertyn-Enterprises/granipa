import Foundation

/// Turns movement with the gesture button held into one swipe per press.
/// Bringing the hand back with the button still down looks just like a swipe
/// the other way, so nothing after the first one counts until it is released.
/// Only directions that do something take part: a hand never moves perfectly
/// sideways, and leaning towards an unused direction must not lose the swipe.
/// Distances are in sensor counts; 1600 DPI is 63 per millimetre.
struct GestureTracker {
    enum Direction: CaseIterable { case up, down, left, right }
    enum Release: Equatable { case click, swipe(Direction), nothing }

    /// Decided while moving. More than the nudge of pressing the button.
    private static let distance = 130
    /// The same before `settling`, when that nudge is most likely.
    private static let earlyDistance = 220
    private static let settling: TimeInterval = 0.12
    /// Decided on release: less than this is a click.
    private static let clickSlack = 70

    private(set) var x = 0
    private(set) var y = 0
    private var directions: Set<Direction> = []
    private var pressedAt: TimeInterval?
    private var hasStarted = false
    private var swiped = false

    mutating func press(at time: TimeInterval, directions: Set<Direction>) {
        self = GestureTracker()
        self.directions = directions
        pressedAt = time
    }

    mutating func move(_ dx: Int, _ dy: Int, at time: TimeInterval) -> Direction? {
        guard let pressedAt, !swiped else { return nil }
        guard hasStarted else {
            // The first report carries all the movement from before the press:
            // the hand coming back from the last swipe, so the wrong way.
            hasStarted = true
            return nil
        }
        x += dx
        y += dy
        let needed = time - pressedAt < Self.settling ? Self.earlyDistance : Self.distance
        guard let direction = direction(beyond: needed) else { return nil }
        swiped = true
        return direction
    }

    mutating func release() -> Release {
        defer { pressedAt = nil }
        guard pressedAt != nil, !swiped else { return .nothing }
        if max(abs(x), abs(y)) < Self.clickSlack { return .click }
        return direction(beyond: Self.clickSlack).map(Release.swipe) ?? .nothing
    }

    private func direction(beyond distance: Int) -> Direction? {
        func along(_ direction: Direction) -> Int {
            switch direction {
            case .up: -y
            case .down: y
            case .left: -x
            case .right: x
            }
        }
        guard let best = directions.max(by: { along($0) < along($1) }), along(best) >= distance
        else { return nil }
        // Clearly aimed at an unused direction.
        return along(best) * 2 >= max(abs(x), abs(y)) ? best : nil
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
