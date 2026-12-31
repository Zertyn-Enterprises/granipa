import Foundation

/// A physical control Grañipa can take over. The rest keep their own function.
public enum LogitechControl: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case back, forward, wheelButton, thumbWheel
    case gestureClick, gestureUp, gestureDown, gestureLeft, gestureRight
    case emojiKey, screenCaptureKey

    public static let mouse: [Self] = [
        .back, .forward, .wheelButton, .thumbWheel,
        .gestureClick, .gestureUp, .gestureDown, .gestureLeft, .gestureRight,
    ]
    public static let keyboard: [Self] = [.emojiKey, .screenCaptureKey]
}

public enum LogitechAction: String, Codable, CaseIterable, Sendable {
    /// The control keeps doing what the device does on its own. For the thumb
    /// wheel that is scrolling sideways.
    case native
    case nothing
    case back, forward
    case missionControl, appExpose, showDesktop, previousDesktop, nextDesktop
    case captureRegion, actionsRing, calculator
    case cut, copy, paste, undo, redo
    /// Thumb wheel only: next tab forwards, previous tab backwards.
    case switchTabs
}

public struct LogitechConfig: Codable, Equatable, Sendable {
    public typealias Bindings = [LogitechControl: LogitechAction]

    public var enabled = false
    /// nil leaves the value the mouse already has.
    public var dpi: Int?
    public var invertScroll = false
    public var bindings: Bindings = [
        .gestureClick: .missionControl, .gestureUp: .missionControl,
        .gestureDown: .appExpose,
        .gestureLeft: .previousDesktop, .gestureRight: .nextDesktop,
    ]
    /// Changes for one app, by bundle identifier.
    public var apps: [String: Bindings] = [:]
    /// Clockwise from the top. At most eight.
    public var ring: [LogitechAction] = [
        .cut, .copy, .paste, .forward, .back, .undo, .redo,
    ]

    public init() {}

    public func action(for control: LogitechControl, app: String?) -> LogitechAction {
        app.flatMap { apps[$0]?[control] } ?? bindings[control] ?? .native
    }

    /// Whether any profile needs the device to hand this control over.
    public func takesOver(_ control: LogitechControl) -> Bool {
        ([bindings] + apps.values).contains { ($0[control] ?? .native) != .native }
    }
}

/// Grañipa → helper, one JSON object per line.
public enum LogitechCommand: Codable, Sendable {
    case configure(LogitechConfig)
    case perform(LogitechAction)
}

/// Helper → Grañipa, one JSON object per line.
public enum LogitechEvent: Codable, Equatable, Sendable {
    /// Names of the devices that are set up and working.
    case devices([String])
    case inputMonitoringDenied
    case showRing
}

/// Splits a byte stream into lines, keeping an unfinished one for later.
public struct LineBuffer: Sendable {
    private var pending = Data()
    public init() {}

    public mutating func append(_ data: Data) -> [Data] {
        pending.append(data)
        var lines = pending.split(separator: 0x0A, omittingEmptySubsequences: false)
        pending = Data(lines.removeLast())
        return lines.filter { !$0.isEmpty }.map { Data($0) }
    }
}
