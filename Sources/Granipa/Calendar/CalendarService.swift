import EventKit
import Foundation
import Observation

struct CalendarMeeting: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let joinURL: URL?
    var participants: [String] = []

    static func extractJoinURL(from texts: [String?]) -> URL? {
        let pattern =
            #"https://[^\s<>"']*(zoom\.us/j/|meet\.google\.com/|teams\.microsoft\.com/l/|webex\.com/)[^\s<>"']*"#
        for text in texts.compactMap({ $0 }) {
            if let range = text.range(of: pattern, options: .regularExpression) {
                var candidate = String(text[range])
                while let last = candidate.last, ".,;)".contains(last) {
                    candidate.removeLast()
                }
                if let url = URL(string: candidate) {
                    return url
                }
            }
        }
        return nil
    }
}

@MainActor
@Observable
final class CalendarService {
    enum Access {
        case unknown
        case granted
        case denied
    }

    private(set) var access: Access = .unknown
    private(set) var upcoming: [CalendarMeeting] = []
    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var changeObserver: NSObjectProtocol?

    func start() {
        guard refreshTask == nil else { return }
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshAsync()
            }
        }
        refreshTask = Task {
            await requestAccess()
            while !Task.isCancelled {
                let auth = EKEventStore.authorizationStatus(for: .event)
                let nextAccess: Access = auth == .fullAccess ? .granted : .denied
                if access != nextAccess { access = nextAccess }
                if access != .granted {
                    if !upcoming.isEmpty { upcoming = [] }
                    try? await Task.sleep(for: .seconds(900), tolerance: .seconds(60))
                    continue
                }
                await refreshAsync()
                try? await Task.sleep(for: .seconds(300), tolerance: .seconds(30))
            }
        }
    }

    private func requestAccess() async {
        do {
            let granted = try await store.requestFullAccessToEvents()
            let next: Access = granted ? .granted : .denied
            if access != next { access = next }
        } catch {
            if access != .denied { access = .denied }
        }
    }

    func refresh() {
        Task { await refreshAsync() }
    }

    private func refreshAsync() async {
        guard access == .granted else { return }
        let fetched = await Task.detached(priority: .utility) {
            let bgStore = EKEventStore()
            let now = Date.now
            let predicate = bgStore.predicateForEvents(
                withStart: now.addingTimeInterval(-3600),
                end: now.addingTimeInterval(48 * 3600),
                calendars: nil)
            return bgStore.events(matching: predicate)
                .filter { !$0.isAllDay && $0.endDate > now }
                .sorted { $0.startDate < $1.startDate }
                .prefix(8)
                .map { event in
                    let baseID = event.eventIdentifier ?? UUID().uuidString
                    // Recurring occurrences share eventIdentifier; suffix start timestamp for uniqueness.
                    let uniqueID = "\(baseID)#\(Int(event.startDate.timeIntervalSince1970))"
                    return CalendarMeeting(
                        id: uniqueID,
                        title: event.title ?? "Untitled event",
                        start: event.startDate,
                        end: event.endDate,
                        joinURL: CalendarMeeting.extractJoinURL(from: [
                            event.url?.absoluteString, event.location, event.notes,
                        ]),
                        participants: (event.attendees ?? []).compactMap { attendee in
                            guard !attendee.isCurrentUser, let name = attendee.name, !name.contains("@") else { return nil }
                            return name
                        })
                }
        }.value
        if upcoming != fetched {
            upcoming = fetched
        }
    }

    func currentEvent(at date: Date = .now) -> CalendarMeeting? {
        upcoming.first { meeting in
            meeting.start.addingTimeInterval(-15 * 60) <= date && date <= meeting.end
        }
    }
}
