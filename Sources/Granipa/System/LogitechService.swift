import AppKit
import IOKit.hid
import LogitechKit
import os

/// Keeps the mouse and keyboard helper running while the feature is on.
/// The helper is its own process, so a fault there cannot end a recording.
@MainActor
@Observable
final class LogitechService {
    static let shared = LogitechService()

    /// Only one program can drive the device; these are the other ones.
    private static let rivals = [
        "org.openlogi.agent": "OpenLogi",
        "com.logi.optionsplus": "Logi Options+",
        "com.logi.cp-dev-mgr": "Logi Options+",
    ]
    private static let log = Logger(subsystem: "com.zertyn.granipa", category: "logitech")

    var config: LogitechConfig {
        didSet {
            guard config != oldValue else { return }
            save()
            update()
        }
    }
    private(set) var devices: [String] = []
    private(set) var needsInputMonitoring = false
    private(set) var rival: String?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var runningApps: NSKeyValueObservation?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var commands: FileHandle?
    @ObservationIgnored private var output = LineBuffer()
    @ObservationIgnored private var launchedAt = Date.distantPast
    @ObservationIgnored private var restartDelay = 1.0
    @ObservationIgnored private let file: URL?

    private init() {
        file = try? AppPaths.supportDirectory().appendingPathComponent("logitech.json")
        config = file.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(LogitechConfig.self, from: $0) } ?? LogitechConfig()
    }

    func start() {
        guard !started else { return }
        started = true
        // Launch notifications skip background apps, which the rivals are.
        runningApps = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            Task { @MainActor in LogitechService.shared.rivalsChanged() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { LogitechService.shared.recheckPermission() }
        }
        rival = Self.runningRival()
        update()
    }

    func requestInputMonitoring() {
        if !IOHIDRequestAccess(kIOHIDRequestTypeListenEvent),
            let pane = URL(string: "\(PermissionCenter.securityPane)?Privacy_ListenEvent")
        {
            NSWorkspace.shared.open(pane)
        }
    }

    func perform(_ action: LogitechAction) { send(.perform(action)) }

    // MARK: Lifecycle

    private func update() {
        guard started else { return }
        let wanted = config.enabled && rival == nil
        if process == nil {
            if wanted { launch() }
        } else if !wanted {
            // The helper gives the devices back when its input closes, then exits.
            closeCommands()
        } else {
            send(.configure(config))
        }
    }

    private func launch() {
        guard let executable = Bundle.main.executableURL?
            .deletingLastPathComponent().appendingPathComponent("GranipaLogitechHelper")
        else { return }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        process.standardInput = input
        process.standardOutput = output
        process.terminationHandler = { _ in
            Task { @MainActor in LogitechService.shared.helperExited() }
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor in LogitechService.shared.receive(data) }
        }
        do {
            try process.run()
        } catch {
            Self.log.error("helper did not start: \(error.localizedDescription, privacy: .public)")
            return
        }
        // A write after the helper dies must fail, not kill Grañipa.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        self.process = process
        self.output = LineBuffer()
        commands = input.fileHandleForWriting
        launchedAt = Date()
        needsInputMonitoring = false
        send(.configure(config))
    }

    private func helperExited() {
        let unexpected = commands != nil
        closeCommands()
        process = nil
        devices = []
        guard unexpected else {
            update()
            return
        }
        restartDelay = Date().timeIntervalSince(launchedAt) > 60 ? 1 : min(restartDelay * 2, 60)
        Self.log.error("helper stopped; restarting in \(self.restartDelay, privacy: .public) s")
        Task {
            try? await Task.sleep(for: .seconds(restartDelay))
            update()
        }
    }

    private func closeCommands() {
        try? commands?.close()
        commands = nil
    }

    private func rivalsChanged() {
        let current = Self.runningRival()
        guard current != rival else { return }
        rival = current
        update()
    }

    private static func runningRival() -> String? {
        NSWorkspace.shared.runningApplications.lazy
            .compactMap { $0.bundleIdentifier.flatMap { rivals[$0] } }.first
    }

    /// The permission only reaches a process that starts after it is granted.
    private func recheckPermission() {
        guard needsInputMonitoring,
            IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        else { return }
        needsInputMonitoring = false
        closeCommands()
    }

    // MARK: Messages

    private func send(_ command: LogitechCommand) {
        guard let commands, var line = try? JSONEncoder().encode(command) else { return }
        line.append(0x0A)
        try? commands.write(contentsOf: line)
    }

    private func receive(_ data: Data) {
        for line in output.append(data) {
            switch try? JSONDecoder().decode(LogitechEvent.self, from: line) {
            case .devices(let names): devices = names
            case .inputMonitoringDenied: needsInputMonitoring = true
            case .showRing: ActionsRingController.shared.show(config.ring)
            case nil: break
            }
        }
    }

    private func save() {
        guard let file else { return }
        do {
            try JSONEncoder().encode(config).write(to: file, options: .atomic)
        } catch {
            Self.log.error("settings not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}
