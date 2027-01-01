import Foundation
import GRDB
import OSLog
import Testing

@testable import Granipa

/// What the person and the Mac’s log are told when the notes cannot be written.
/// No AI program runs here.
@MainActor
@Suite struct NotesFailureTests {
    private struct Quoting: LocalizedError {
        var errorDescription: String? { "Nora said the budget is closed" }
    }

    /// Still processing, so that asking for notes leaves its transcript alone.
    private func meeting(in db: AppDatabase) throws -> Meeting {
        var meeting = Meeting.new(title: "Plan", language: "en-US")
        meeting.notesMarkdown = "Budget"
        meeting.status = .processing
        try db.save(meeting)
        return meeting
    }

    @Test(arguments: [true, false])
    func aFailureIsToldOnce(looking: Bool) async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = try meeting(in: db)
        let app = AppState(database: db)
        app.selectedMeetingID = looking ? meeting.id : nil
        await app.enhanceNow(meetingID: meeting.id, options: .init(providerID: "nobody"))
        let told = "Notes not written. The chosen AI isn’t available. Choose another one in Settings → AI."
        #expect(app.enhancementError(for: meeting.id) == told)
        #expect(app.loadError == (looking ? nil : told))
    }

    @Test(arguments: [
        (LLMError.nonZeroExit(1, ""), "stopped before finishing"),
        (.nonZeroExit(1, "Error: Nora said the budget is closed"), "stopped before finishing"),
        (.crashed(11, ""), "stopped before finishing"),
        (.nonZeroExit(1, "You have reached your usage limit. It resets at 6 PM."), "reached its usage limit"),
        (.nonZeroExit(1, "Error: 429 Too Many Requests (auth ok)"), "reached its usage limit"),
        (.nonZeroExit(1, "API Error: Connection error."), "Check your internet connection"),
        (.nonZeroExit(1, "Invalid API key · Please run /login"), "isn’t signed in"),
        (.terminated, "took too long"),
        (.emptyOutput, "didn’t answer"),
        (.executableNotFound("claude"), "isn’t installed on this Mac"),
    ])
    func theMessageSaysWhatHappenedAndWhatToDo(error: LLMError, happened: String) {
        let message = MeetingProcessor.enhancementFailureMessage(error, providerID: "claude")
        #expect(message.hasPrefix("Claude ") && message.contains(happened))
        #expect(message.contains("Settings → AI") || message.contains("try again"))
        for word in ["CLI", "LLM", "code 1", "signal", "PATH", "Enhancement", "Nora"] {
            #expect(!message.contains(word), "\(message)")
        }
    }

    @Test func theLogKeepsOnlyTheKindOfFailure() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = try meeting(in: db)
        let processor = MeetingProcessor(
            database: db,
            host: .init(update: { _ in throw Quoting() }, folder: { _ in nil }, reportError: { _ in }))
        let start = Date.now
        guard case .failed(let message) = await processor.enhance(
            meetingID: meeting.id, options: .init(providerID: "nobody", templateID: "other"))
        else { Issue.record("It had to fail"); return }
        #expect(!message.contains("Nora"))

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        var lines: [String] = []
        for _ in 0..<50 where lines.isEmpty {
            lines = try store.getEntries(
                at: store.position(date: start.addingTimeInterval(-1)),
                matching: NSPredicate(format: "subsystem == %@ AND category == %@", "com.zertyn.granipa", "llm"))
                .map(\.composedMessage).filter { $0.contains(meeting.id) }
            if lines.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(lines.count == 1 && lines.first?.contains("Quoting") == true)
        #expect(lines.allSatisfy { !$0.contains("Nora") })
        #expect(MeetingProcessor.enhancementFailureKind(LLMError.nonZeroExit(1, "Nora: not logged in"))
            == "LLMError.nonZeroExit (signedOut)")
    }
}
