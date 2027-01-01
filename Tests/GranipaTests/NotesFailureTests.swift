import Foundation
import GRDB
import SwiftUI
import Synchronization
import Testing

@testable import Granipa

/// What the person and the Mac’s log are told when the notes cannot be written.
/// No AI program runs here, only a script in its place.
@MainActor
@Suite(.serialized) struct NotesFailureTests {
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
        let told = "The chosen AI isn’t available. Choose another one in Settings → AI."
        #expect(app.enhancementError(for: meeting.id) == "Notes not written. " + told)
        #expect(app.notesAlert == (inAWindow ? told : nil))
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
        let told = try #require(app.processor?.enhanceErrors[meeting.id]?.message)
        #expect(app.notesAlert == (opensMeeting ? nil : told))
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
        app.updateProviderStatus(LLMProviders.currentID, .signedOut)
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

    @Test func diagnosticsStayOutOfNotesAndNotifications() async throws {
        let (app, meetings) = try pending(1)
        let id = meetings[0].id
        try await withProgram(["echo 'Request rejected: token=FAKE_PRIVATE_VALUE' >&2; exit 1"]) {
            let result = await app.enhance(meetingID: id)
            let notice = MeetingProcessor.completionNotice(
                title: "Plan", transcriptionFailed: false, enhancement: try #require(result))
            let message = try #require(app.enhancementError(for: id))
            #expect(!String(reflecting: result).contains("FAKE_PRIVATE_VALUE"))
            for text in [message, notice.body] {
                #expect(!text.contains("FAKE_PRIVATE_VALUE"))
                #expect(text.contains("stopped before finishing"))
            }
        }
    }

    @Test func failedSessionQuestionIsNotASignOut() async throws {
        let (app, meetings) = try pending(1)
        try await withProgram(["echo 'Not logged in' >&2; exit 1"], session: "exit 1") {
            try await writePending(meetings, in: app, providerID: "claude")
            #expect(app.homeProviderIssue == nil)
            #expect(app.notesAlert?.contains("stopped before finishing") == true)
            #expect(app.enhancementError(for: meetings[0].id)?.contains("stopped before finishing") == true)
        }
    }

    @Test func twoKindsAreToldOnceEach() async throws {
        let (app, meetings) = try pending(4)
        let calls = try await withProgram(
            ["echo 'diagnostic one' >&2; exit 1", "exit 0", "echo 'diagnostic two' >&2; exit 2", Self.notes]
        ) { try await writePending(meetings, in: app, providerID: "claude") }
        #expect(calls == 4)
        #expect(app.meetings.filter { $0.summary == "Closed." }.count == 1)
        let told = try #require(app.notesAlert)
        for words in ["stopped before finishing", "didn’t answer"] {
            #expect(told.components(separatedBy: words).count == 2)
        }
        #expect(!told.contains("diagnostic"))
    }

    @Test func aDifferentAIInOneMeetingDoesNotWarnOnHome() async throws {
        let (app, meetings) = try pending(1)
        let other = LLMProviders.currentID == "codex" ? "claude" : "codex"
        try await withProgram(["exit 1"], session: "echo 'Not logged in' >&2; exit 1") {
            app.summaryOnScreen = meetings[0].id
            await app.enhanceNow(meetingID: meetings[0].id, options: .init(providerID: other))
            app.summaryOnScreen = nil
            #expect(app.enhancementError(for: meetings[0].id)?.contains("isn’t signed in") == true)
            #expect(app.notesAlert == nil)
            #expect(app.homeProviderIssue == nil)
        }
    }

    @Test(arguments: [
        ("claude", "echo 'Not logged in. Run claude auth login.'; exit 1", true),
        ("claude", "echo 'Not signed in' >&2; exit 1", true),
        ("claude", "echo 'Unknown option --text' >&2; exit 1", false),
        ("codex", "echo 'Not logged in' >&2; exit 1", true),
        ("codex", "echo 'Logged in using ChatGPT' >&2", false),
        ("codex", "echo 'Could not verify: Not signed in' >&2; exit 1", false),
        ("codex", "echo 'Cannot check credentials' >&2; exit 1", false),
        ("grok", "echo 'Not signed in: token expired'", true),
        ("grok", "echo 'Not logged in' >&2", true),
        ("grok", "echo 'Not logged into workspace' >&2; exit 1", false),
        ("grok", "exit 1", false),
        ("gemini", "echo 'Not logged in'; exit 1", false),
    ])
    func onlyAnExplicitSessionAnswerCounts(providerID: String, session: String, signedOut: Bool) async throws {
        try await withProgram(["echo 'Not logged in FAKE_PRIVATE_VALUE' >&2; exit 1"], session: session) {
            let error = await #expect(throws: LLMError.self) {
                _ = try await LLMService.generate(providerID: providerID, prompt: "Hi", timeout: 20)
            }
            let raw = try #require(error)
            let failure = AIFailure(raw, providerID: providerID)
            #expect(failure.kind == (signedOut ? .signedOut : .stopped))
            #expect(!failure.message.contains("FAKE_PRIVATE_VALUE"))
            #expect(!raw.localizedDescription.contains("FAKE_PRIVATE_VALUE"))
            #expect(raw.testDetail.contains("FAKE_PRIVATE_VALUE"))
        }
    }

    @Test(arguments: [("gemini", 41, true), ("gemini", 1, false), ("codex", 41, false)])
    func onlyGeminiConfirmsWithACode(provider: String, code: Int, signedOut: Bool) async throws {
        try await withProgram(["echo 'Please set an Auth method' >&2; exit \(code)"]) {
            let error = await #expect(throws: LLMError.self) {
                _ = try await LLMService.generate(providerID: provider, prompt: "Hi", timeout: 20)
            }
            let failure = AIFailure(try #require(error), providerID: provider)
            #expect(failure.needsSetup == signedOut)
        }
    }

    @Test(arguments: ["claude", "codex", "gemini", "grok"])
    func aFailedQuestionDoesNotStreamDiagnostics(provider: String) async throws {
        let diagnostic = #"{"type":"result","is_error":true,"result":"FAKE_PRIVATE_VALUE"}"#
        try await withProgram(["echo '\(diagnostic)'; exit 1"]) {
            let pieces = Mutex("")
            await #expect(throws: LLMError.self) {
                _ = try await LLMService.stream(providerID: provider, prompt: "Hi") { chunk in
                    pieces.withLock { $0 += chunk }
                }
            }
            #expect(pieces.withLock { $0.isEmpty })
        }
    }

    @Test func fallbackStillReturnsTheAnswerOnlyOnce() async throws {
        let count = try await withProgram(["echo 'unknown flag --verbose'; exit 1", "printf Answer"]) {
            let pieces = Mutex("")
            let answer = try await LLMService.stream(providerID: "claude", prompt: "Hi") { chunk in
                pieces.withLock { $0 += chunk }
            }
            #expect(answer == "Answer")
            #expect(pieces.withLock { $0 } == answer)
        }
        #expect(count == 2)
    }

    @Test func theDefaultWarningSurvivesMeetingNoticesUntilDismissedOrFixed() async throws {
        let (app, meetings) = try pending(1)
        let id = meetings[0].id
        let provider = LLMProviders.currentID
        let other = provider == "codex" ? "claude" : "codex"
        try await withProgram(
            ["exit 41", Self.notes, "exit 41", Self.notes, "exit 41"],
            session: "echo 'Not signed in'; exit 1"
        ) {
            app.selectedMeetingID = id
            app.summaryOnScreen = id
            await app.enhanceNow(meetingID: id)
            #expect(app.notesAlert == nil && app.homeProviderIssue == nil)
            app.selectedMeetingID = nil
            app.summaryOnScreen = nil
            let warning = try #require(app.homeProviderIssue)
            #expect(warning.contains("isn’t signed in"))
            await app.enhanceNow(meetingID: id, options: .init(providerID: other))
            #expect(app.homeProviderIssue == warning)
            app.dismissedProviderIssue = true
            #expect(app.homeProviderIssue == nil)
            await app.enhanceNow(meetingID: id)
            #expect(app.homeProviderIssue == nil && app.notesAlert == warning)
            app.notesAlert = nil
            await app.enhanceNow(meetingID: id)
            #expect(app.homeProviderIssue == nil && app.enhancementError(for: id) == nil)
            await app.enhanceNow(meetingID: id)
            #expect(app.homeProviderIssue == warning && app.notesAlert == nil)
        }
    }

    @Test(arguments: [SidebarDestination.home, .tasks])
    func aBatchStopsOnSignOutAndKeepsBothReasonsTogether(destination: SidebarDestination) async throws {
        let (app, meetings) = try pending(4, destination: destination)
        let count = try await withProgram(
            [Self.notes, "exit 0", "exit 41", Self.notes], session: "echo 'Not signed in'; exit 1"
        ) {
            try await writePending(meetings, in: app, providerID: LLMProviders.currentID)
        }
        #expect(count == 3)
        let messages = [app.homeProviderIssue, app.notesAlert].compactMap { $0 }
        #expect(messages.count == 1)
        let notice = try #require(messages.first)
        #expect(notice.contains("didn’t answer") && notice.contains("isn’t signed in"))
        app.sidebarDestination = .home
        #expect(app.homeProviderIssue?.contains("isn’t signed in") == true)
    }

    @Test func sameProviderAndKindAreTheOnlyIdentity() {
        let stopped = AIFailure(LLMError.nonZeroExit(1, "first"), providerID: "codex")
        let crashed = AIFailure(LLMError.crashed(9, "second"), providerID: "codex")
        let other = AIFailure(LLMError.nonZeroExit(1, "first"), providerID: "grok")
        #expect(stopped == crashed && stopped != other)
    }

    @Test(arguments: [
        (LLMError.nonZeroExit(1, "private"), "stopped before finishing"),
        (.crashed(11, "private"), "stopped before finishing"),
        (.signedOut("private"), "isn’t signed in"),
        (.terminated, "took too long"),
        (.emptyOutput, "didn’t answer"),
        (.executableNotFound("claude"), "isn’t installed on this Mac"),
    ])
    func messagesSayWhatToDo(error: LLMError, happened: String) {
        let failure = AIFailure(error, providerID: "claude")
        #expect(failure.message.hasPrefix("Claude ") && failure.message.contains(happened))
        #expect(failure.message.contains("Settings → AI"))
        #expect(!failure.message.contains("private"))
        #expect(failure.needsSetup == ["isn’t signed in", "isn’t installed on this Mac"].contains(happened))
    }
}
