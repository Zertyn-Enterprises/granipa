import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct LLMRunnerTests {
    @Test func echoesStdin() async throws {
        let output = try await LLMRunner.run(
            executable: URL(fileURLWithPath: "/bin/cat"),
            arguments: [],
            stdin: "hello world",
            timeout: 10)
        #expect(output.stdout == "hello world")
    }

    @Test func nonZeroExitThrows() async {
        await #expect(throws: LLMError.self) {
            _ = try await LLMRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/false"),
                arguments: [],
                stdin: nil,
                timeout: 10)
        }
    }

    @Test func failureWithoutStderrReportsStdout() async {
        // The claude CLI prints API errors (e.g. a safeguard refusal) on
        // stdout and exits 1 with stderr empty.
        do {
            _ = try await LLMRunner.run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "echo 'API Error: safeguards flagged this session'; exit 1"],
                stdin: nil,
                timeout: 10)
            Issue.record("expected a failure")
        } catch {
            #expect(error.localizedDescription.contains("API Error: safeguards flagged this session"))
        }
    }

    @Test func timeoutTerminatesProcess() async {
        await #expect(throws: LLMError.self) {
            _ = try await LLMRunner.run(
                executable: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["30"],
                stdin: nil,
                timeout: 0.5)
        }
    }

    @Test func timeoutIsReportedWhenTheCLIExitsCleanlyOnSIGTERM() async {
        // grok traps SIGTERM and exits 143, so the kill looks like a normal exit.
        do {
            _ = try await LLMRunner.run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "trap 'exit 143' TERM; while :; do sleep 0.1; done"],
                stdin: nil,
                timeout: 0.5)
            Issue.record("expected a timeout")
        } catch {
            #expect(error.localizedDescription.contains("timed out"))
        }
    }

    @Test func largeStdinDoesNotDeadlock() async throws {
        let big = String(repeating: "x", count: 300_000)
        let output = try await LLMRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/wc"),
            arguments: ["-c"],
            stdin: big,
            timeout: 15)
        #expect(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "300000")
    }

    @Test func childIgnoringLargeStdinDoesNotRaiseSIGPIPE() async throws {
        let output = try await LLMRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/true"),
            arguments: [],
            stdin: String(repeating: "x", count: 300_000),
            timeout: 15)
        #expect(output.stdout.isEmpty)
        // The stdin writer runs detached; give a pending EPIPE time to land here.
        try await Task.sleep(for: .milliseconds(300))
    }
}

@Suite struct LLMProviderTests {
    @Test func grokRunsHeadlessWithoutToolsAndSupportsLowEffort() throws {
        let grok = try #require(LLMProviders.spec(id: "grok"))
        #expect(grok.arguments.contains("--prompt-file"))
        #expect(grok.arguments.contains("--tools"))
        let fast = grok.resolvedArguments(streaming: false, fast: true)
        #expect(fast.args.contains("--reasoning-effort"))
        #expect(fast.args.contains("low"))
    }
}

@Suite struct EnhancementServiceTests {
    @Test func actionItemDoneRoundTripsAndLegacyDecodes() throws {
        let legacy = #"[{"text": "Send deck", "owner": "Ana"}]"#
        let decoded = ActionItem.decodeList(from: legacy)
        #expect(decoded.count == 1)
        #expect(decoded[0].done == nil)

        var item = decoded[0]
        item.done = true
        let encoded = ActionItem.encodeList([item])
        let roundTrip = ActionItem.decodeList(from: encoded)
        #expect(roundTrip[0].done == true)
    }

    @Test func parsesPlainJSON() throws {
        let raw = """
            {"title": "Roadmap sync", "summary": "We synced.", "enhanced_notes": "## Notes",
             "action_items": [{"text": "Send deck", "owner": "Ana"}], "email_draft": "Hi all"}
            """
        let result = try EnhancementService.parse(raw)
        #expect(result.title == "Roadmap sync")
        #expect(result.actionItems?.first?.owner == "Ana")
    }

    @Test func parsesFencedJSONWithProse() throws {
        let raw = """
            Here is the JSON you asked for:
            ```json
            {"title": "T", "summary": "S", "enhanced_notes": "N", "action_items": [], "email_draft": "E"}
            ```
            Let me know if you need anything else.
            """
        let result = try EnhancementService.parse(raw)
        #expect(result.title == "T")
        #expect(result.emailDraft == "E")
    }

    @Test func parsesJSONWithRawControlCharactersInStrings() throws {
        let raw = "{\"title\": \"T\", \"summary\": \"S\", "
            + "\"enhanced_notes\": \"## Notes\n- one\n- two\", "
            + "\"action_items\": [], \"email_draft\": \"Hi\"}"
        let result = try EnhancementService.parse(raw)
        #expect(result.title == "T")
        #expect(result.enhancedNotes == "## Notes\n- one\n- two")
    }

    @Test func salvagesRawReportStrippingFences() {
        let fenced = "```json\n# Report\n- point\n```"
        #expect(EnhancementService.salvagedReport(from: fenced) == "# Report\n- point")
        let plain = "# Report\n- point"
        #expect(EnhancementService.salvagedReport(from: plain) == "# Report\n- point")
    }

    @Test func parseFailsWithoutJSON() {
        #expect(throws: EnhancementError.self) {
            _ = try EnhancementService.parse("no json here")
        }
    }

    @Test func transcriptInterleavesByTime() {
        let segments = [
            TranscriptSegment.new(
                meetingID: "m", channel: .system, speaker: "Them", text: "second",
                startSeconds: 65, endSeconds: 67, isFinal: true),
            TranscriptSegment.new(
                meetingID: "m", channel: .mic, speaker: "Me", text: "first",
                startSeconds: 2, endSeconds: 4, isFinal: true),
        ]
        let text = EnhancementService.transcriptText(segments: segments)
        #expect(text == "[0:02] Me: first\n[1:05] Them: second")
    }

    @Test func promptIncludesNotesTemplateAndTranscript() {
        let prompt = EnhancementService.buildPrompt(
            template: MeetingTemplate.builtins[0],
            notes: "- my note",
            transcript: "[0:01] Me: hola")
        #expect(prompt.contains("- my note"))
        #expect(prompt.contains("Open questions"))
        #expect(prompt.contains("Zero duplication"))
        #expect(prompt.contains("[0:01] Me: hola"))
        #expect(prompt.contains("email_draft"))
    }

    @Test func promptAddressesTheReaderInTheSecondPerson() {
        let prompt = EnhancementService.buildPrompt(
            template: nil, notes: "", transcript: "[0:01] Me: te mando el presupuesto")
        #expect(prompt.contains(#"labelled "Me" is the reader"#))
        #expect(prompt.contains("second person"))
        #expect(prompt.contains("never in the third person"))
        #expect(prompt.contains("email_draft"))
        #expect(prompt.contains("first person"))
    }

    @Test func templateSeedsExist() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let templates = try db.fetchTemplates()
        #expect(templates.count == MeetingTemplate.builtins.count)
        #expect(templates.allSatisfy { $0.isBuiltin })
        #expect(templates.contains { $0.name == "Interview" })
    }
}
