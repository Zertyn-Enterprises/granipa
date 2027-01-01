import Foundation
import GRDB
import OSLog
import SwiftUI
import Testing

@testable import Granipa

/// What the person and the Mac’s log are told when the notes cannot be written.
/// No AI program runs here, only a script in its place.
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

    /// The page itself says whether the notice is in view.
    @Test(arguments: [(nil, true), ("summary", false), ("my notes", true)] as [(String?, Bool)])
    func aFailureIsToldOnce(open: String?, inAWindow: Bool) async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = try meeting(in: db)
        let app = AppState(database: db)
        app.selectedMeetingID = open == nil ? nil : meeting.id
        let window = open.map { show(MeetingDetailView(meeting: meeting, preferNotes: $0 != "summary"), in: app) }
        defer { window?.contentView = nil }
        try await settle(until: { app.summaryOnScreen != nil || open != "summary" })
        #expect((app.summaryOnScreen == meeting.id) == (open == "summary"))

        await app.enhanceNow(meetingID: meeting.id, options: .init(providerID: "nobody"))
        let told = "Notes not written. The chosen AI isn’t available. Choose another one in Settings → AI."
        #expect(app.enhancementError(for: meeting.id) == told)
        #expect(app.loadError == (inAWindow ? told : nil))
    }

    @Test func leavingTheSummaryTakesItsNoticeOutOfView() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = try meeting(in: db)
        let app = AppState(database: db)
        let window = show(MeetingDetailView(meeting: meeting), in: app)
        try await settle(until: { app.summaryOnScreen == meeting.id })
        #expect(app.summaryOnScreen == meeting.id)
        window.contentView = NSHostingView(rootView: Text("Settings"))
        try await settle(until: { app.summaryOnScreen == nil })
        #expect(app.summaryOnScreen == nil)
    }

    /// Asked from Home: whoever opens the meeting while its notes are being
    /// written reads it there, and not again in a window on top.
    @Test(arguments: [true, false])
    func aFailureAskedFromHomeIsToldOnce(opensMeeting: Bool) async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = try meeting(in: db)
        let app = AppState(database: db)
        try await writePending([meeting], in: app, providerID: "nobody") {
            if opensMeeting { app.summaryOnScreen = meeting.id }
        }
        let told = try #require(app.enhancementError(for: meeting.id))
        #expect(app.loadError == (opensMeeting ? nil : told))
    }

    /// One comes out and then the session ends: it says so wherever the person
    /// is, and only once if Home already does.
    @Test(arguments: [SidebarDestination.home, .tasks])
    func aSessionThatEndsHalfwayIsToldOnce(destination: SidebarDestination) async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meetings = try (0..<3).map { _ in try meeting(in: db) }
        let app = AppState(database: db)
        app.sidebarDestination = destination
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("granipa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("program")
        try """
            #!/bin/sh
            cat > /dev/null
            if [ -e "\(folder.path)/asked" ]; then echo "Not logged in · Please run /login" >&2; exit 1; fi
            touch "\(folder.path)/asked"
            echo '{"summary":"Closed.","enhanced_notes":"## Budget","action_items":[]}'
            """.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)

        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        try await LLMProviders.$standIn.withValue(program) {
            try await writePending(meetings, in: app, providerID: "claude")
        }
        #expect(app.meetings.filter { $0.summary == "Closed." }.count == 1)
        #expect(NSApplication.shared.windows.contains { !before.contains(ObjectIdentifier($0)) && $0 is NSPanel })
        #expect(meetings.compactMap { app.enhancementError(for: $0.id) }.count == 1)
        #expect(app.aiProviderIssue != nil)
        #expect((app.homeProviderIssue != nil) == (destination == .home))
        #expect((app.loadError?.contains("Claude isn’t signed in") == true) == (destination != .home))
    }

    private func writePending(
        _ meetings: [Meeting], in app: AppState, providerID: String, during: () -> Void = {}
    ) async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "llmProvider")
        defaults.set(providerID, forKey: "llmProvider")
        defer { defaults.set(previous, forKey: "llmProvider") }
        app.enhancePendingMeetings(meetings.map(\.id))
        during()
        try await settle(until: { app.batchEnhanceProgress == nil })
        #expect(app.batchEnhanceProgress == nil)
    }

    /// Never ordered in: nothing shows up on the screen of whoever runs this.
    private func show(_ view: some View, in app: AppState) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless,
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environment(app))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func settle(until done: () -> Bool) async throws {
        for _ in 0..<1_000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test(arguments: [
        "You are logged in as nora@example.com. Error: 500 Internal Server Error",
        "Already signed in. The server is overloaded, try again later.",
        "Loaded cached credentials.\nError: 503 Service Unavailable",
        "Login successful\nAPI Error: 529 overloaded_error",
        "Auth: ok. Internal error at line 401",
        "Using API key from login session. Error: model not found",
        "SyntaxError: Invalid or unexpected token",
        "The author of the request is unknown",
        "You're already logged in, no need to sign in again. Server error.",
    ])
    func aFailureAfterSigningInIsNotASignInFailure(detail: String) {
        #expect(!MeetingProcessor.looksLikeAuthFailure(detail))
        #expect(LLMError.nonZeroExit(1, detail).reason == .stopped)
    }

    @Test(arguments: [
        "Not logged in · Please run /login",
        "You are not signed in.",
        "Claude isn’t signed in.",
        "Invalid API key · Fix external API key",
        "OAuth token has expired. Please obtain a new token.",
        "OAuth token revoked",
        "Failed to authenticate. API Error: 401 {\"type\":\"error\"}",
        "{\"type\":\"authentication_error\",\"message\":\"Invalid authentication credentials\"}",
        "unexpected status 401 Unauthorized: Missing bearer or basic authentication in header",
        "Your access token could not be refreshed. Please log out and sign in again.",
        "Request failed with status code 401",
        "Please set an Auth method in your settings.json",
        "API key not valid. Please pass a valid API key.",
        "Loaded cached credentials.\nError: UNAUTHENTICATED",
        "Could not load the default credentials.",
        "Login required. Run `grok login`.",
        "You have been logged out.",
        "Your session has expired.",
        "You must be logged in to do this.",
    ])
    func aSignInFailureIsRecognized(detail: String) {
        #expect(MeetingProcessor.looksLikeAuthFailure(detail))
        #expect(LLMError.nonZeroExit(1, detail).reason == .signedOut)
    }

    /// Writing the pending notes stops early on this message, so it has to be
    /// recognized for every AI, and only on this one.
    @Test(arguments: LLMProviders.all.map(\.id))
    func onlyTheSignInMessageReadsAsOne(providerID: String) {
        for (error, signedOut) in [
            (LLMError.nonZeroExit(1, "Not logged in"), true), (.nonZeroExit(1, ""), false),
            (.nonZeroExit(1, "usage limit"), false), (.nonZeroExit(1, "fetch failed"), false),
            (.terminated, false), (.emptyOutput, false), (.executableNotFound(providerID), false),
        ] {
            let message = MeetingProcessor.enhancementFailureMessage(error, providerID: providerID)
            #expect(MeetingProcessor.looksLikeAuthFailure(message) == signedOut, "\(message)")
        }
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
