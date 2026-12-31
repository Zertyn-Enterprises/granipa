import AppKit

/// Sends desktop changes one at a time. macOS drops a change of direction that
/// arrives while a desktop is still sliding, so each waits for the last one.
@MainActor
final class DesktopSwitcher {
    /// A slide takes about 0.6 s. Past the last desktop nothing ever arrives.
    private static let longestSlide: TimeInterval = 0.8
    private static let maximumWaiting = 3

    private let press: (_ right: Bool) -> Void
    private var waiting: [Bool] = []
    private var timeout: Task<Void, Never>?

    init(press: @escaping (_ right: Bool) -> Void) {
        self.press = press
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.arrived() }
        }
    }

    func move(right: Bool) {
        guard waiting.count < Self.maximumWaiting else { return }
        waiting.append(right)
        if timeout == nil { next() }
    }

    private func next() {
        guard !waiting.isEmpty else { return }
        press(waiting.removeFirst())
        timeout = Task {
            try? await Task.sleep(for: .seconds(Self.longestSlide))
            if !Task.isCancelled { arrived() }
        }
    }

    private func arrived() {
        timeout?.cancel()
        timeout = nil
        next()
    }
}
