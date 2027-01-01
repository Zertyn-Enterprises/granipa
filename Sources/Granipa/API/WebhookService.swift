import CryptoKit
import Foundation

enum WebhookService {
    static let maxAttempts = 5

    static func signature(payload: Data, secret: String) -> String {
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        return "sha256=" + mac.map { String(format: "%02x", $0) }.joined()
    }

    static func backoff(attempts: Int) -> TimeInterval {
        30 * pow(4, Double(attempts - 1))
    }

    static func enqueue(event: WebhookEvent, payload: some Encodable, database: AppDatabase) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? database.enqueueDeliveries(event: event, payload: String(decoding: data, as: UTF8.self))
    }

    private static let deliveries = SingleFlight()

    /// A rescheduled loop waits for the in-flight delivery to settle before
    /// re-reading the queue. Otherwise it spins on the same due timestamp.
    static func deliverDue(database: AppDatabase) async {
        await deliveries.run(waitUntilIdle: true) { await deliverDuePass(database: database) }
    }

    private static func deliverDuePass(database: AppDatabase) async {
        for _ in 0..<5 {
            guard !Task.isCancelled else { return }
            guard let due = try? database.dueDeliveries(), !due.isEmpty else { break }
            await withTaskGroup(of: (WebhookDelivery, Bool?).self) { group in
                for (delivery, webhook) in due {
                    group.addTask {
                        let outcome = await send(delivery: delivery, webhook: webhook)
                        return (delivery, outcome)
                    }
                }
                for await (delivery, outcome) in group {
                    // Task cancellation must not consume a retry attempt.
                    guard let success = outcome else { continue }
                    var updated = delivery
                    updated.attempts += 1
                    if success {
                        updated.status = "delivered"
                    } else if updated.attempts >= maxAttempts {
                        updated.status = "failed"
                    } else {
                        updated.nextAttemptAt = Date(
                            timeIntervalSinceNow: backoff(attempts: updated.attempts))
                    }
                    try? database.updateDelivery(updated)
                }
            }
            if due.count < 20 { break }
        }
        try? database.pruneCompletedDeliveries()
    }

    private static func send(delivery: WebhookDelivery, webhook: Webhook) async -> Bool? {
        guard let url = URL(string: webhook.url),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host, !host.isEmpty
        else {
            return false
        }
        let body = Data(delivery.payload.utf8)
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(delivery.event, forHTTPHeaderField: "X-Granipa-Event")
        request.setValue(delivery.id, forHTTPHeaderField: "X-Granipa-Delivery")
        request.setValue(
            signature(payload: body, secret: webhook.secret),
            forHTTPHeaderField: "X-Granipa-Signature")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200..<300).contains(http.statusCode)
        } catch is CancellationError {
            return nil
        } catch let urlError as URLError where urlError.code == .cancelled {
            return nil
        } catch {
            return false
        }
    }
}

/// Runs one pass at a time. A request made while a pass runs causes exactly
/// one more pass of the running caller's work once it ends (requests made in
/// the meantime coalesce). The scheduler can also await the idle state.
actor SingleFlight {
    private var running = false
    private var requestedAgain = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run(waitUntilIdle: Bool = false, _ pass: @Sendable () async -> Void) async {
        guard !running else {
            requestedAgain = true
            if waitUntilIdle {
                await withCheckedContinuation { waiters.append($0) }
            }
            return
        }
        running = true
        repeat {
            requestedAgain = false
            await pass()
        } while requestedAgain
        running = false
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

struct MeetingStartedPayload: Encodable {
    let event = "meeting.started"
    let timestamp: Date
    let meeting: MeetingSummaryDTO
}

struct MeetingCompletedPayload: Encodable {
    let event = "meeting.completed"
    let timestamp: Date
    let meeting: MeetingDetailDTO
    let transcript: [SegmentDTO]
}

struct NotesEnhancedPayload: Encodable {
    let event = "notes.enhanced"
    let timestamp: Date
    let meeting: MeetingDetailDTO
}
