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
    /// is, only once, and the rest are not tried.
    @Test(arguments: [SidebarDestination.home, .tasks])
    func aSessionThatEndsHalfwayIsToldOnce(destination: SidebarDestination) async throws {
        let (app, meetings) = try pending(3, destination: destination)
        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        let calls = try await withProgram(
            [Self.notes, "echo 'Request failed' >&2; exit 1"], session: "echo 'Not logged in' >&2; exit 1"
        ) { try await writePending(meetings, in: app, providerID: "claude") }
        #expect(calls == 2)
        #expect(app.meetings.filter { $0.summary == "Closed." }.count == 1)
        #expect(NSApplication.shared.windows.contains { !before.contains(ObjectIdentifier($0)) && $0 is NSPanel })
        #expect(app.aiProviderIssue?.hasPrefix("Claude isn’t signed in. Run \"claude\"") == true)
        #expect((app.homeProviderIssue != nil) == (destination == .home))
        #expect((app.loadError?.contains("Claude isn’t signed in") == true) == (destination != .home))
        app.sidebarDestination = .home
        #expect((app.homeProviderIssue != nil) == (destination == .home), "Home says again what the window said")
    }

    /// Other failures do not stop the rest, and one notice tells every reason,
    /// even if the program gives each failure a number of its own.
    @Test func everyReasonIsToldInOneNotice() async throws {
        let (app, meetings) = try pending(4)
        let limit = "echo 'You have hit your limit, resets at 6 PM (req_0123456789abcdef'$n')' >&2; exit 1"
        let calls = try await withProgram([limit, "echo 'Connection error.' >&2; exit 1", limit, Self.notes]) {
            try await writePending(meetings, in: app, providerID: "claude")
        }
        #expect(calls == 4)
        #expect(app.meetings.filter { $0.summary == "Closed." }.count == 1)
        let told = try #require(app.loadError)
        for words in ["Notes not written.", "You have hit your limit, resets at 6 PM", "“Connection error.”"] {
            #expect(told.components(separatedBy: words).count == 2, "\(told)")
        }
        #expect(app.aiProviderIssue == nil)
    }

    /// With another reason to tell, the one Home would show goes with it.
    @Test func homeDoesNotRepeatWhatGoesWithTheOthers() async throws {
        let (app, meetings) = try pending(3)
        let calls = try await withProgram(
            ["echo 'Connection error.' >&2; exit 1", "exit 1"],
            session: "if [ $n -eq 1 ]; then echo 'Logged in'; else echo 'Not logged in' >&2; exit 1; fi"
        ) { try await writePending(meetings, in: app, providerID: "codex") }
        #expect(calls == 2)
        let told = try #require(app.loadError)
        #expect(told.contains("“Connection error.”") && told.contains("Codex isn’t signed in"))
        #expect(app.homeProviderIssue == nil)
    }

    /// Scrolled to the end, Home still shows the notice.
    @Test func theHomeNoticeStaysInViewWhenScrolled() async throws {
        let (app, _) = try pending(60)
        let window = show(HomeView(), in: app)
        defer { window.contentView = nil }
        func topAtTheEnd() async throws -> Data {
            let view = try #require(window.contentView)
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(100))
                view.layoutSubtreeIfNeeded()
                let scroll = try #require(scrollView(in: view))
                let end = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
                #expect(end > 500)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: end))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            let top = NSRect(x: 0, y: view.isFlipped ? 0 : view.bounds.height - 60, width: view.bounds.width, height: 60)
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: top))
            view.cacheDisplay(in: top, to: image)
            return try #require(image.tiffRepresentation)
        }
        let without = try await topAtTheEnd()
        let again = try await topAtTheEnd()
        app.setAIProviderIssue("Claude isn’t signed in.")
        let with = try await topAtTheEnd()
        #expect(again == without && with != without)
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 500 { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    private func pending(
        _ count: Int, destination: SidebarDestination = .home
    ) throws -> (AppState, [Meeting]) {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meetings = try (0..<count).map { _ in try meeting(in: db) }
        let app = AppState(database: db)
        app.sidebarDestination = destination
        return (app, meetings)
    }

    private nonisolated static let notes =
        ###"echo '{"summary":"Closed.","enhanced_notes":"## Budget","action_items":[]}'"###

    /// Runs a script in place of the AI program: each call takes the next of
    /// `answers`, and `session` is what it says when asked whether it is
    /// signed in. Both know in `n` how many calls there have been.
    @discardableResult
    private func withProgram(
        _ answers: [String], session: String = "echo 'Logged in'", _ body: () async throws -> Void
    ) async throws -> Int {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("granipa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("program")
        let calls = folder.appendingPathComponent("calls")
        let cases = answers.enumerated().map { "\($0.offset + 1)) \($0.element);;" }.joined(separator: "\n")
        try """
            #!/bin/sh
            n=$(cat "\(calls.path)" 2>/dev/null || echo 0)
            case "$1 $2" in "auth status"|"login status"|"whoami ") \(session); exit;; esac
            cat > /dev/null
            n=$((n + 1)); echo $n > "\(calls.path)"
            case $n in
            \(cases)
            esac
            """.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        try await LLMProviders.$standIn.withValue(program) { try await body() }
        let count = try? String(contentsOf: calls, encoding: .utf8)
        return Int(count?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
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

    /// Only the program’s own answer counts, never what it printed when it failed.
    @Test(arguments: [
        ("claude", "echo 'Not logged in. Run claude auth login to authenticate.'; exit 1", true),
        ("claude", "exit 1", true),
        ("claude", "echo 'Login method: Claude account'", false),
        ("claude", "echo \"error: unknown option '--text'\" >&2; exit 1", false),
        ("codex", "echo 'Not logged in' >&2; exit 1", true),
        ("codex", "echo 'Logged in using ChatGPT' >&2", false),
        ("codex", "echo 'Error checking login status: disk is full' >&2; exit 1", false),
        ("grok", "echo 'Not logged in: token expired'", true),
        ("grok", "echo 'Not logged in: token expired' >&2; exit 1", true),
        ("grok", "echo 'Logged in (unable to fetch user details)'", false),
        ("grok", "exit 1", false),
        ("gemini", "echo 'Not logged in'; exit 1", false),
    ])
    func onlyTheProgramSaysItIsSignedOut(providerID: String, session: String, signedOut: Bool) async throws {
        try await withProgram(["echo 'Not logged in · Please run /login' >&2; exit 1"], session: session) {
            let error = await #expect(throws: LLMError.self) {
                _ = try await LLMService.generate(providerID: providerID, prompt: "Hi", timeout: 20)
            }
            let failure = try #require(error)
            #expect(failure.needsSetup == signedOut)
            let message = MeetingProcessor.enhancementFailureMessage(failure, providerID: providerID)
            #expect(message.contains("isn’t signed in") == signedOut, "\(message)")
            #expect(message.contains("said “Not logged in · Please run /login”") == !signedOut, "\(message)")
            // What Settings shows when testing it.
            let hint = try #require(LLMProviders.spec(id: providerID)?.loginHint)
            #expect(failure.localizedDescription.prefix(180).contains(hint) == signedOut)
        }
    }

    @Test(arguments: [(41, true), (1, false)])
    func geminiSaysItWithItsExitCode(code: Int, signedOut: Bool) async throws {
        try await withProgram(["echo 'Please set an Auth method' >&2; exit \(code)"]) {
            let error = await #expect(throws: LLMError.self) {
                _ = try await LLMService.generate(providerID: "gemini", prompt: "Hi", timeout: 20)
            }
            #expect(error?.needsSetup == signedOut)
        }
    }

    /// While it streams, its words come inside an event.
    @Test(arguments: [
        ("claude", #"{"type":"result","is_error":true,"result":"Usage limit reached"}"#, "Usage limit reached"),
        ("claude", #"{"type":"result","is_error":true,"errors":["No such model"]}"#, "No such model"),
        ("gemini", #"{"type":"result","status":"error","error":{"message":"Quota exceeded"}}"#, "Quota exceeded"),
        ("claude", #"{"type":"system","subtype":"init"}"#, nil),
    ] as [(String, String, String?)])
    func aStreamThatFailsGivesItsWords(providerID: String, event: String, words: String?) async throws {
        try await withProgram(["echo '\(event)'; exit 1"]) {
            let error = await #expect(throws: LLMError.self) {
                _ = try await LLMService.stream(providerID: providerID, prompt: "Hi", timeout: 20) { _ in }
            }
            #expect(error != nil && error?.lastWords == words)
        }
    }

    @Test(arguments: [
        ("Loaded cached credentials.\nError: 503 Service Unavailable\n", "Error: 503 Service Unavailable"),
        ("\u{1B}[31mYou’ve hit your limit · resets 3pm\u{1B}[0m", "You’ve hit your limit · resets 3pm"),
        ("Error: fetch failed\n    at run (file:///a/b.js:10:5)\n    at c.js:1:2\n}\n\nNode.js v22.1.0", "Error: fetch failed"),
        ("  \n--\n", nil),
        (String(repeating: "long ", count: 60), String(repeating: "long ", count: 32).dropLast() + "…"),
    ] as [(String, String?)])
    func itsLastWordsAreShownAsTheyAre(detail: String, words: String?) {
        #expect(LLMError.nonZeroExit(1, detail).lastWords == words)
        #expect(LLMError.crashed(11, detail).lastWords == words)
    }

    @Test(arguments: [
        (LLMError.nonZeroExit(1, ""), "stopped before finishing"),
        (.crashed(11, ""), "stopped before finishing"),
        (.nonZeroExit(1, "API Error: Connection error."), "stopped and said “API Error: Connection error.”"),
        (.signedOut("claude"), "isn’t signed in"),
        (.terminated, "took too long"),
        (.emptyOutput, "didn’t answer"),
        (.executableNotFound("claude"), "isn’t installed on this Mac"),
    ])
    func theMessageSaysWhatHappenedAndWhatToDo(error: LLMError, happened: String) {
        let message = MeetingProcessor.enhancementFailureMessage(error, providerID: "claude")
        #expect(message.hasPrefix("Claude ") && message.contains(happened))
        #expect(message.contains("Settings → AI"))
        // Only these stop the rest of a batch.
        #expect(error.needsSetup == ["isn’t signed in", "isn’t installed on this Mac"].contains(happened))
        for word in ["CLI", "LLM", "code 1", "signal", "PATH", "Enhancement"] {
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
        for (error, kind) in [
            (LLMError.nonZeroExit(1, "Nora: not logged in"), "nonZeroExit"), (.signedOut("claude"), "signedOut"),
            (.terminated, "terminated"), (.emptyOutput, "emptyOutput"),
        ] { #expect(MeetingProcessor.enhancementFailureKind(error) == "LLMError." + kind) }
    }
}
