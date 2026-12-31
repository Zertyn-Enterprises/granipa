import AVFoundation
import CoreGraphics
import Foundation
import GRDB
import SwiftUI
import Synchronization
import Testing

@testable import Granipa

@Suite struct ReliabilityAndPerfRegressionTests {

    // MARK: - Audio capture & file writing (3-ch 96 kHz mic regression)

    @Test func channelFileWriterSaves3Channel96kHzInterleavedMicAudio() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-reg-3ch96k-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let micURL = dir.appendingPathComponent("mic.m4a")
        let writer = ChannelFileWriter(url: micURL, bitRate: 96_000, maxChannels: 1)

        // Exact hardware format that triggered CoreAudio 'fmt?' (1718449215) on Mac mic array.
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Unknown | 3)!
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 96_000,
            interleaved: true,
            channelLayout: layout)
        let frameCount: AVAudioFrameCount = 4_800  // 50 ms at 96 kHz
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let ptr = try #require(buffer.audioBufferList.pointee.mBuffers.mData?
            .assumingMemoryBound(to: Float.self))
        for frame in 0..<Int(frameCount) {
            let sample = Float(sin(2.0 * .pi * 440.0 * Double(frame) / 96_000.0)) * 0.5
            ptr[frame * 3] = sample
            ptr[frame * 3 + 1] = sample
            ptr[frame * 3 + 2] = sample
        }

        for chunkIndex in 0..<10 {
            writer.write(buffer, startSeconds: Double(chunkIndex) * 0.05)
        }
        #expect(writer.audioFramesWritten > 0)
        writer.close()

        let readBack = try AVAudioFile(forReading: micURL)
        #expect(readBack.length > 0)
        #expect(readBack.processingFormat.sampleRate == 48_000)
        #expect(readBack.processingFormat.channelCount == 1)

        // Post-close write must never truncate or overwrite the closed recording.
        let sizeBefore = try FileManager.default.attributesOfItem(atPath: micURL.path)[.size] as? Int64
        let framesBefore = writer.audioFramesWritten
        writer.write(buffer, startSeconds: 1.0)
        #expect(writer.audioFramesWritten == framesBefore)
        let sizeAfter = try FileManager.default.attributesOfItem(atPath: micURL.path)[.size] as? Int64
        #expect(sizeAfter == sizeBefore)
    }

    @Test func channelFileWriterSaves3Channel96kHzDeinterleavedMicAudio() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-reg-3ch96k-deint-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let micURL = dir.appendingPathComponent("mic.m4a")
        let writer = ChannelFileWriter(url: micURL, bitRate: 96_000, maxChannels: 1)

        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Unknown | 3)!
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 96_000,
            interleaved: false,
            channelLayout: layout)
        let frameCount: AVAudioFrameCount = 4_800
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channels = try #require(buffer.floatChannelData)
        for frame in 0..<Int(frameCount) {
            let sample = Float(sin(2.0 * .pi * 440.0 * Double(frame) / 96_000.0)) * 0.4
            channels[0][frame] = sample
            channels[1][frame] = sample
            channels[2][frame] = sample
        }

        writer.write(buffer, startSeconds: 0)
        writer.write(buffer, startSeconds: 0.05)
        writer.close()

        let readBack = try AVAudioFile(forReading: micURL)
        #expect(readBack.length > 0)
        #expect(readBack.processingFormat.channelCount == 1)
    }

    @Test func rmsLevelDetectsTransientInSecondHalfOfInterleavedStereoAndInt16() throws {
        let stereoInterleaved = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let stereoBuf = try #require(
            AVAudioPCMBuffer(pcmFormat: stereoInterleaved, frameCapacity: 1_000))
        stereoBuf.frameLength = 1_000
        let ptr = try #require(stereoBuf.audioBufferList.pointee.mBuffers.mData?
            .assumingMemoryBound(to: Float.self))
        for i in 0..<2_000 { ptr[i] = 0 }
        // Place signal strictly in the second half (frames 700..999).
        for frame in 700..<1_000 {
            ptr[frame * 2] = 0.8
        }
        #expect(stereoBuf.rmsLevel > 0.1)

        let int16Format = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false))
        let int16Buf = try #require(AVAudioPCMBuffer(pcmFormat: int16Format, frameCapacity: 512))
        int16Buf.frameLength = 512
        let int16Data = try #require(int16Buf.int16ChannelData)
        for frame in 0..<512 {
            int16Data[0][frame] = 16_384  // ~0.5 full scale
        }
        #expect(int16Buf.rmsLevel > 0.45 && int16Buf.rmsLevel < 0.55)
    }

    // MARK: - LLM CLI & Enhancement

    @Test func grokUsesPromptFileAndGeminiUsesStdin() throws {
        let grok = try #require(LLMProviders.spec(id: "grok"))
        #expect(grok.arguments.contains("--prompt-file"))
        #expect(grok.arguments.contains(LLMProviderSpec.promptFilePlaceholder))
        #expect(!grok.arguments.contains(LLMProviderSpec.promptPlaceholder))
        #expect(grok.loginHint.contains("grok login"))

        let gemini = try #require(LLMProviders.spec(id: "gemini"))
        #expect(gemini.promptViaStdin)
        #expect(!gemini.arguments.contains(LLMProviderSpec.promptPlaceholder))
    }

    @Test func llmFailureDetailFallsBackToStdoutWhenStderrEmpty() {
        #expect(LLMRunner.failureDetail(stderr: "  \n ", stdout: "Not logged in") == "Not logged in")
        #expect(LLMRunner.failureDetail(stderr: "boom", stdout: "ignored") == "boom")
    }

    @MainActor
    @Test func enhancementFailureMessageRecognizesNotLoggedInWithProviderHint() {
        let error = LLMError.nonZeroExit(1, "Error: Not logged in. Please authenticate.")
        let message = MeetingProcessor.enhancementFailureMessage(error, providerID: "grok")
        #expect(message.contains("grok login"))
        #expect(message.contains("Settings → AI"))
    }

    @Test func enhancementParserSkipsStrayBracesInSurroundingProse() throws {
        let raw = """
            Sure! Here is the structured JSON output (note: {placeholder} ignored):
            {
              "title": "Architecture Sync",
              "summary": "Agreed on WAL mode.",
              "enhanced_notes": "## Notes\\n- Enabled WAL mode",
              "action_items": [{"text": "Ship fix", "owner": "Alex"}],
              "email_draft": "Thanks everyone."
            }
            Hope that helps {team}!
            """
        let parsed = try EnhancementService.parse(raw)
        #expect(parsed.title == "Architecture Sync")
        #expect(parsed.summary == "Agreed on WAL mode.")
        #expect(parsed.actionItems?.count == 1)
    }

    // MARK: - OCR

    @Test func ocrResolvesRegionCodesAndGroupsLinesLeftToRight() {
        let supported = ["en-US", "es-ES", "fr-FR", "fil-PH"]
        let resolved = OCRService.resolveRecognitionLanguages(
            preferred: ["es-MX", "fil-PH", "fi-FI", "en-GB"],
            supported: supported)
        #expect(resolved == ["es-ES", "fil-PH", "en-US"])

        // Vision uses bottom-left origin: larger midY = higher on screen.
        let blocks = [
            OCRService.TextBlock(text: "World", box: CGRect(x: 0.45, y: 0.80, width: 0.2, height: 0.05)),
            OCRService.TextBlock(text: "Hello", box: CGRect(x: 0.10, y: 0.81, width: 0.2, height: 0.05)),
            OCRService.TextBlock(text: "Second line", box: CGRect(x: 0.10, y: 0.60, width: 0.4, height: 0.05)),
        ]
        #expect(OCRService.layoutObservations(blocks) == "Hello World\nSecond line")
    }

    // MARK: - Post-recording pipeline, ChunkFan, & SpeakerMapping

    @Test func batchTranscriptionDeliveryAndDiarizerConfigMatchPerfContract() {
        #expect(TranscriptionDelivery.batch.reportingOptions.isEmpty)
        #expect(TranscriptionDelivery.batch.taskPriority == .utility)
        #expect(TranscriptionDelivery.batch.modelRetention == .whileInUse)
        #if canImport(FluidAudio)
        if case .maskSimilarity(let threshold) = DiarizationService.diarizerConfig.embedding.skipStrategy {
            #expect(abs(threshold - 0.95) < 0.0001)
        } else {
            Issue.record("Expected .maskSimilarity(threshold: 0.95) skip strategy")
        }
        #endif
    }

    @Test func chunkFanSubscribeAfterFinishTerminatesImmediately() async {
        let fan = ChunkFan()
        fan.finish()
        let (stream, _) = fan.subscribe()
        var count = 0
        for await _ in stream {
            count += 1
        }
        #expect(count == 0)
    }

    @Test func speakerMappingRelabelBreaksTiesDeterministically() {
        let seg = TranscriptSegment(
            id: "s1", meetingID: "m1", channel: .system, speaker: "Them",
            text: "Hello", startSeconds: 1.0, endSeconds: 3.0, isFinal: true)
        let spans = [
            SpeakerSpan(speakerID: "SPEAKER_B", start: 2.0, end: 3.0),
            SpeakerSpan(speakerID: "SPEAKER_A", start: 1.0, end: 2.0),
        ]
        let relabeled = SpeakerMapping.relabel(segments: [seg], spans: spans)
        #expect(relabeled.first?.speaker == "Speaker SPEAKER_A")

        let reversed = SpeakerMapping.relabel(segments: [seg], spans: spans.reversed())
        #expect(reversed.first?.speaker == "Speaker SPEAKER_A")
    }

    // MARK: - SQLite v9 indexes, search uniqueness, webhook filtering, pruning

    @Test func databaseV9IndexesAndQueriesWorkCleanly() throws {
        let db = try AppDatabase(writer: try DatabaseQueue())
        let indexes = try db.writer.read { conn in
            try String.fetchAll(
                conn,
                sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE 'idx_%'")
        }
        #expect(indexes.contains("idx_transcriptSegment_meeting_final_start"))
        #expect(indexes.contains("idx_meeting_createdAt"))
        #expect(indexes.contains("idx_webhookDelivery_status_nextAttempt"))
        #expect(indexes.contains("idx_dictationEntry_createdAt_id"))
        #expect(indexes.contains("idx_clipboardItem_type_createdAt"))

        // Search returns a meeting only once even when multiple segments match.
        var meeting = Meeting.new(title: "Weekly Sync", language: "en-US")
        meeting.id = "m-search"
        meeting.status = .ready
        try db.save(meeting)
        try db.saveSegments([
            TranscriptSegment(
                id: "1", meetingID: meeting.id, channel: .mic, speaker: "Me",
                text: "quarterly budget review", startSeconds: 0, endSeconds: 2, isFinal: true),
            TranscriptSegment(
                id: "2", meetingID: meeting.id, channel: .system, speaker: "Them",
                text: "budget approved", startSeconds: 3, endSeconds: 5, isFinal: true),
        ])
        let found = try db.searchMeetings(query: "budget")
        #expect(found.map(\.id) == [meeting.id])

        // Disabled webhooks are excluded from dueDeliveries and hasEnabledWebhook.
        var disabledHook = Webhook.new()
        disabledHook.url = "https://example.com/hook"
        disabledHook.enabled = false
        disabledHook.events = WebhookEvent.meetingCompleted.rawValue
        try db.save(disabledHook)
        #expect(try db.hasEnabledWebhook(for: .meetingCompleted) == false)
        try db.writer.write { conn in
            try WebhookDelivery(
                id: "d1", webhookID: disabledHook.id, event: WebhookEvent.meetingCompleted.rawValue,
                payload: "{}", attempts: 0, nextAttemptAt: .distantPast, status: "pending"
            ).insert(conn)
        }
        #expect(try db.dueDeliveries(now: .now).isEmpty)

        // Dictation insert + prune keeps the N newest rows.
        for i in 0..<5 {
            let entry = DictationEntry(
                id: "e\(i)",
                text: "Entry \(i)",
                createdAt: Date(timeIntervalSince1970: Double(1_000 + i)),
                durationSeconds: 2.0,
                wordCount: 2,
                sourceApp: "Notes")
            try db.insertAndPruneDictationEntry(entry, keep: 3)
        }
        let snapshot = try db.fetchDictationLibrarySnapshot(limit: 10)
        #expect(snapshot.total == 3)
        #expect(snapshot.entries.map(\.id) == ["e4", "e3", "e2"])
    }

    // MARK: - HTTP, URL validation, LanguageDetection, UI clock safety

    @Test func http400AndURLValidatorsRejectMalformedInputs() {
        #expect(HTTPResponse.error(400, "bad").statusText == "Bad Request")
        #expect(RewriteClient.completionsURL(from: "file:///etc/passwd") == nil)
        #expect(RewriteClient.completionsURL(from: "localhost:11434/v1") == nil)
        #expect(RewriteClient.completionsURL(from: "http://") == nil)
        #expect(RewriteClient.completionsURL(from: "https://api.x.ai/v1")?.absoluteString
            == "https://api.x.ai/v1/chat/completions")
        #expect(ClipboardClassifier.classify("http://") == .text)
        #expect(ClipboardClassifier.classify("https://example.com/path") == .link)
    }

    @Test func languageDetectionAvoidsEmptyProbeAndThreeLetterCollision() {
        let decision = LanguageDetection.decide(
            [
                LanguageProbeResult(localeID: "en-US", text: "", confidence: 0.99),
                LanguageProbeResult(localeID: "es-ES", text: "hola equipo buenas tardes", confidence: 0.72),
            ],
            force: true)
        #expect(decision == "es-ES")
        #expect(!LanguageDetection.probeIncludesLanguage(["fil-PH"], of: "fi-FI"))
    }

    @MainActor
    @Test func formattingHelpersHandleNonFiniteValuesSafely() {
        #expect(MeetingPlaybackBar.clock(.nan) == "0:00")
        #expect(MeetingPlaybackBar.clock(.infinity) == "0:00")
        #expect(MeetingPlaybackBar.clock(-12) == "0:00")
        #expect(DictationLibraryFormat.duration(.nan) == "0:00")
        #expect(DictationLibraryFormat.duration(.infinity) == "0:00")
        #expect(
            RecordingTimer.elapsed(
                from: Date(timeIntervalSince1970: 0),
                to: Date(timeIntervalSince1970: 3_661)) == "01:01:01")
    }

    // MARK: - Dictation overlay hosting, mismatch recovery, speaker ID normalization

    @MainActor
    @Test func dictationOverlayMountsHostingViewOnFreshPanel() {
        #if DEBUG
        let controller = DictationController(testHooks: DictationTestHooks())
        let overlay = DictationOverlayController()
        overlay.attach(controller)
        #expect(!overlay.isHosted)
        overlay.setVisible(true)
        #expect(overlay.isHosted)
        overlay.setVisible(false)
        #endif
    }

    @Test func languageMismatchDetectsGarbledEnglishUnderSpanishLocale() {
        let garbledEnglish =
            "I just think if he invest I'm happy to invest the same, it's really person specific thing. "
            + "Because he has people who gamble, I mean kindt sff and s especulation, but they actual all doing really, really well."
        #expect(
            LanguageDetection.detectedMismatchLocale(
                transcriptSample: garbledEnglish,
                chosenLocale: "es-ES",
                candidates: ["es-ES", "en-US"]) == "en-US")
        #expect(
            LanguageDetection.detectedMismatchLocale(
                transcriptSample: garbledEnglish,
                chosenLocale: "en-US",
                candidates: ["es-ES", "en-US"]) == nil)
        #expect(
            LanguageDetection.detectedMismatchLocale(
                transcriptSample: "OK yeah sure.",
                chosenLocale: "es-ES",
                candidates: ["es-ES", "en-US"]) == nil)
    }

    @Test func diarizationNormalizesSpeakerIDs() {
        #expect(DiarizationService.normalizeSpeakerID("S1") == "1")
        #expect(DiarizationService.normalizeSpeakerID("s02") == "2")
        #expect(DiarizationService.normalizeSpeakerID("SPEAKER_01") == "1")
        #expect(DiarizationService.normalizeSpeakerID("speaker 03") == "3")
        #expect(DiarizationService.normalizeSpeakerID("3") == "3")
        #expect(DiarizationService.normalizeSpeakerID("A") == "A")
    }

    @Test func fileMeetingTranscriberRecoversOnceFromLanguageMismatch() async throws {
        let defaults = UserDefaults.standard
        let savedLast = defaults.string(forKey: "lastSpeechLocale")
        let savedProbes = defaults.string(forKey: "probeLocales")
        defaults.set("es-ES", forKey: "lastSpeechLocale")
        defaults.set("es-ES,en-US", forKey: "probeLocales")
        defer {
            if let savedLast { defaults.set(savedLast, forKey: "lastSpeechLocale") }
            else { defaults.removeObject(forKey: "lastSpeechLocale") }
            if let savedProbes { defaults.set(savedProbes, forKey: "probeLocales") }
            else { defaults.removeObject(forKey: "probeLocales") }
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-reg-mismatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try AppDatabase(writer: try DatabaseQueue())
        let meeting = Meeting.new(title: "Sync", language: "auto")
        try db.save(meeting)

        // Write a valid tiny silent m4a so hasAudioToTranscribe returns true while
        // the speech probe finds no loud speech and falls back to lastSpeechLocale ("es-ES").
        let sysURL = dir.appendingPathComponent("system.m4a")
        let writer = ChannelFileWriter(url: sysURL, bitRate: 64_000, maxChannels: 1)
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        silence.frameLength = 4_800
        writer.write(silence, startSeconds: 0)
        writer.close()
        let micURL = dir.appendingPathComponent("missing-mic.m4a")

        let seenLocales = Mutex<[String]>([])
        let boundary = FileMeetingTranscriber.Boundary(
            installModel: { _ in },
            analyzeChannel: { req in
                let id = req.locale.identifier(.bcp47)
                seenLocales.withLock { $0.append(id) }
                let text =
                    id.hasPrefix("es")
                    ? "I just think if he invests I am happy to invest the same amount, it is really a person specific thing and the team is doing really well."
                    : "I just think if he invests I am happy to invest the same amount, it is really a person specific thing and the team is doing really well."
                return [
                    TranscriptSegment(
                        id: UUID().uuidString,
                        meetingID: req.meetingID,
                        channel: req.channel,
                        speaker: "Them",
                        text: text,
                        startSeconds: 1,
                        endSeconds: 8,
                        isFinal: true)
                ]
            },
            isInstalled: { _ in true })

        let result = await FileMeetingTranscriber.transcribe(
            micURL: micURL,
            systemURL: sysURL,
            meetingID: meeting.id,
            language: "auto",
            database: db,
            boundary: boundary)

        #expect(result.outcome == .completed(localeID: "en-US"))
        #expect(result.language == "en-US")
        #expect(seenLocales.withLock { $0 } == ["es-ES", "en-US"])
    }

    // MARK: - FTS5 search, Glossary, Progress, Turn Grouping, Citations, Tasks

    @Test func fts5SearchSupportsDiacriticsPrefixHitsAndCascadeDeletes() throws {
        let db = try AppDatabase(writer: try DatabaseQueue())
        let meeting = Meeting.new(title: "Reunión Paveto", language: "es-ES")
        try db.save(meeting)
        let firstSeg = TranscriptSegment(
            id: "s1", meetingID: meeting.id, channel: .system, speaker: "Brian",
            text: "Revisamos la distribución del presupuesto anual", startSeconds: 74, endSeconds: 80,
            isFinal: true)
        let secondSeg = TranscriptSegment(
            id: "s2", meetingID: meeting.id, channel: .mic, speaker: "Me",
            text: "Presupuesto aprobado para España", startSeconds: 120, endSeconds: 125,
            isFinal: true)
        try db.saveSegments([firstSeg, secondSeg])

        // Diacritic-insensitive title match via FTS5.
        #expect(try db.searchMeetings(query: "reunion").map(\.id) == [meeting.id])
        // Prefix transcript match returns the earliest matching segment for jump-to-line.
        let hits = try db.searchMeetingHits(query: "presup")
        #expect(hits.count == 1)
        #expect(hits[0].matchedSegmentID == "s1")
        #expect(hits[0].matchedStartSeconds == 74)
        #expect(hits[0].matchedSpeaker == "Brian")
        // Overwriting via save keeps FTS5 free of duplicates.
        var renamed = meeting
        renamed.title = "Sync actualizado"
        try db.save(renamed)
        #expect(try db.searchMeetings(query: "Paveto").isEmpty)
        #expect(try db.searchMeetings(query: "actualizado").map(\.id) == [meeting.id])
        // Literal symbol queries fall back to LIKE so "100%" never matches plain numbers.
        #expect(AppDatabase.ftsQuery(for: "100%") == nil)
        #expect(try db.searchMeetings(query: "100%").isEmpty)
        // meetingIDsWithFinalSegments reflects stored final transcript rows.
        #expect(try db.meetingIDsWithFinalSegments() == [meeting.id])
        // Deleting a meeting clears both meeting_fts and segment_fts.
        try db.deleteMeeting(id: meeting.id)
        #expect(try db.searchMeetings(query: "presupuesto").isEmpty)
        #expect(try db.meetingIDsWithFinalSegments().isEmpty)
    }

    @Test func glossaryDeduplicatesCaseInsensitivelyAndInjectsIntoPrompt() {
        let parsed = Glossary.parse("Zertyn, grañipa\nzertyn; Paveto,  Brian \n")
        #expect(parsed == ["Zertyn", "grañipa", "Paveto", "Brian"])
        let prompt = EnhancementService.buildPrompt(
            template: nil, notes: "", transcript: "[0:01] Me: hi", vocabulary: parsed)
        #expect(prompt.contains("Preferred vocabulary"))
        #expect(prompt.contains("Zertyn, grañipa, Paveto, Brian"))
        let plainPrompt = EnhancementService.buildPrompt(
            template: nil, notes: "", transcript: "[0:01] Me: hi")
        #expect(!plainPrompt.contains("Preferred vocabulary"))
    }

    @Test func transcriptGroupingMergesConsecutiveSameSpeakerTurns() {
        let base: [TranscriptSegment] = [
            TranscriptSegment(
                id: "1", meetingID: "m", channel: .system, speaker: "Speaker 1",
                text: "First line", startSeconds: 10, endSeconds: 14, isFinal: true),
            TranscriptSegment(
                id: "2", meetingID: "m", channel: .system, speaker: "Speaker 1",
                text: "Second line shortly after", startSeconds: 15, endSeconds: 20, isFinal: true),
            TranscriptSegment(
                id: "3", meetingID: "m", channel: .system, speaker: "Speaker 1",
                text: "After a long pause", startSeconds: 80, endSeconds: 84, isFinal: true),
            TranscriptSegment(
                id: "4", meetingID: "m", channel: .mic, speaker: "Me",
                text: "Reply", startSeconds: 85, endSeconds: 87, isFinal: true),
        ]
        let grouped = TranscriptGrouping.group(base, maxGapSeconds: 45)
        #expect(grouped.map(\.isContinuation) == [false, true, false, false])
    }

    @Test func citationParserExtractsMeetingAndLibraryCitations() {
        let timestamps = CitationParser.extractTimestamps(
            from: "Agreed on launch [2:15], repeated at [2:15], invalid [1:75], long [1:02:05].",
            maxDuration: 4_000)
        #expect(timestamps.map(\.label) == ["2:15", "1:02:05"])
        #expect(timestamps.map(\.seconds) == [135, 3_725])

        let m1 = Meeting.new(title: "Design", language: "en-US")
        let m2 = Meeting.new(title: "Sales", language: "en-US")
        let lib = CitationParser.extractLibraryCitations(
            from: "See [#1 4:10] and [#2] (ignore [#9 1:00]).",
            meetings: [m1, m2])
        #expect(lib.count == 2)
        #expect(lib[0].meetingID == m1.id)
        #expect(lib[0].seconds == 250)
        #expect(lib[1].meetingID == m2.id)
        #expect(lib[1].seconds == 0)
    }

    @Test func fileMeetingTranscriberForwardsVocabularyAndProgress() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-reg-prog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try AppDatabase(writer: try DatabaseQueue())
        let meeting = Meeting.new(title: "Sync", language: "en-US")
        try db.save(meeting)

        let micURL = dir.appendingPathComponent("mic.m4a")
        let writer = ChannelFileWriter(url: micURL, bitRate: 64_000, maxChannels: 1)
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        silence.frameLength = 4_800
        writer.write(silence, startSeconds: 0)
        writer.close()

        let progressEvents = Mutex<[Double]>([])
        let seenVocab = Mutex<[String]>([])
        let boundary = FileMeetingTranscriber.Boundary(
            installModel: { _ in },
            analyzeChannel: { req in
                seenVocab.withLock { $0 = req.vocabulary }
                await req.onProgress?(0.5)
                return []
            })

        _ = await FileMeetingTranscriber.transcribe(
            micURL: micURL,
            systemURL: dir.appendingPathComponent("missing.m4a"),
            meetingID: meeting.id,
            language: "en-US",
            database: db,
            onProgress: { _, value in progressEvents.withLock { $0.append(value) } },
            vocabulary: ["Zertyn", "Paveto"],
            boundary: boundary)

        #expect(seenVocab.withLock { $0 } == ["Zertyn", "Paveto"])
        #expect(progressEvents.withLock { $0 } == [0, 0.5, 1])
    }

    @Test func taskWorkspaceIncludesOnlySourcesWithActionItems() {
        var withTasks = Meeting.new(title: "Has tasks", language: "en-US")
        withTasks.actionItemsJSON = ActionItem.encodeList([ActionItem(text: "Ship", owner: nil, done: false)])
        let withoutTasks = Meeting.new(title: "Empty", language: "en-US")
        var catalog = TaskCatalog()
        catalog.update(meetings: [withTasks, withoutTasks], personal: [])
        #expect(catalog.entries.map(\.meetingID) == [withTasks.id])
        #expect(catalog.openCount == 1)
    }

    // MARK: - Streaming Ask, Voiceprints (v11), Pre-Meeting Brief, Exports, Audio Storage

    @Test func incrementalUTF8DecoderPreservesSplitMultiByteCharacters() {
        let sample = "Reunión Grañipa — café 🚀 listo"
        let bytes = Array(sample.utf8)
        var decoder = IncrementalUTF8Decoder()
        var reconstructed = ""
        for byte in bytes {
            reconstructed += decoder.append(Data([byte]))
        }
        reconstructed += decoder.finish()
        #expect(reconstructed == sample)
    }

    @Test func llmRunnerStreamsChunksAndDecoderParsesClaudeAndGeminiNDJSON() async throws {
        let chunks = Mutex<[String]>([])
        let output = try await LLMRunner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'hola '; printf 'Grañipa'"],
            stdin: nil,
            timeout: 10
        ) { chunk in
            chunks.withLock { $0.append(chunk) }
        }
        #expect(output.stdout == "hola Grañipa")
        #expect(chunks.withLock { $0.joined() } == "hola Grañipa")

        var claude = LLMStreamDecoder(format: .ndjson)
        let d1 = claude.push("{\"type\":\"stream_event\",\"event\":{\"delta\":{\"text\":\"Hi \"}}}\n")
        let d2 = claude.push("{\"type\":\"stream_event\",\"event\":{\"delta\":{\"text\":\"there\"}}}")
        let d3 = claude.finish()
        #expect(d1 == "Hi ")
        #expect(d2 == "")
        #expect(d3 == "there")
        #expect(claude.finalText(rawStdout: "") == "Hi there")

        var gemini = LLMStreamDecoder(format: .ndjson)
        let g1 = gemini.push("{\"type\":\"message\",\"role\":\"assistant\",\"content\":\"Done\",\"delta\":true}\n")
        #expect(g1 == "Done")
        #expect(gemini.finalText(rawStdout: "") == "Done")

        let claudeSpec = try #require(LLMProviders.spec(id: "claude"))
        let fastStream = claudeSpec.resolvedArguments(streaming: true, fast: true)
        #expect(fastStream.format == .ndjson)
        #expect(fastStream.args.contains("--no-session-persistence"))
        #expect(fastStream.args.contains("--strict-mcp-config"))
        #expect(fastStream.args.contains("--effort"))
        #expect(LLMService.looksLikeUnsupportedFlag("error: unknown option '--strict-mcp-config'"))
    }

    @Test func askServiceSelectsRelevantWindowsAndLinkifiesCitations() {
        var segs: [TranscriptSegment] = []
        for i in 0..<80 {
            let text = i == 52
                ? "We finalized the Kubernetes pricing tier for Spain."
                : "General filler conversation turn number \(i) with routine status updates."
            segs.append(
                TranscriptSegment(
                    id: "s\(i)", meetingID: "m", channel: .system, speaker: "Brian",
                    text: text, startSeconds: Double(i * 10), endSeconds: Double(i * 10 + 8),
                    isFinal: true))
        }
        let excerpt = MeetingAskService.selectRelevantTranscript(
            segments: segs, question: "What was decided about Kubernetes pricing?", limit: 900)
        #expect(excerpt.contains("Kubernetes pricing"))
        #expect(excerpt.count <= 900)

        let linked = CitationParser.linkifyTimestamps(in: "See [2:15] for details.", maxDuration: 500)
        #expect(linked == "See [2:15](granipa-cite://t/135) for details.")
        let libLinked = CitationParser.linkifyLibraryCitations(
            in: "Compare [#1 1:05] and [#2].", meetingCount: 2)
        #expect(libLinked == "Compare [#1 1:05](granipa-cite://m/1/65) and [#2](granipa-cite://m/2/0).")
    }

    @Test func voiceprintMathAndV11DatabaseRoundTrip() throws {
        let vA: [Float] = [1, 0, 0, 0]
        let vB: [Float] = [0, 1, 0, 0]
        let vANear: [Float] = [0.95, 0.31, 0, 0]

        #expect(VoiceprintMath.decode(VoiceprintMath.encode(vA)) == vA)
        #expect(VoiceprintMath.cosineSimilarity(vA, vANear) > 0.9)
        #expect(VoiceprintMath.cosineSimilarity(vA, vB) < 0.01)
        #expect(!VoiceprintMath.isEnrollableName("Speaker 1"))
        #expect(!VoiceprintMath.isEnrollableName("Me"))
        #expect(VoiceprintMath.isEnrollableName("María"))

        let db = try AppDatabase(writer: try DatabaseQueue())
        let m = Meeting.new(title: "Sync", language: "es-ES")
        try db.save(m)
        try db.saveSegments([
            TranscriptSegment(
                id: "s1", meetingID: m.id, channel: .system, speaker: "Speaker 1",
                text: "Hola", startSeconds: 1, endSeconds: 3, isFinal: true)
        ])
        try db.saveMeetingSpeakerEmbeddings(meetingID: m.id, embeddings: ["Speaker 1": vA])

        let remembered = try db.renameSpeakerAndEnrollVoiceprint(
            meetingID: m.id, from: "Speaker 1", to: "María")
        #expect(remembered)

        let prints = try db.fetchVoiceprints()
        #expect(prints.count == 1)
        #expect(prints[0].name == "María")
        #expect(prints[0].sampleCount == 1)

        // Greedy 1-to-1 match assigns only the closer speaker to María.
        let matched = VoiceprintMath.match(
            meetingEmbeddings: ["Speaker 1": vANear, "Speaker 2": vB],
            known: prints)
        #expect(matched == ["Speaker 1": "María"])

        // Re-enrolling case-insensitively merges embedding and bumps sampleCount.
        try db.enrollVoiceprint(name: "maría", vector: vANear)
        let updated = try db.fetchVoiceprints()
        #expect(updated.count == 1)
        #expect(updated[0].sampleCount == 2)

        try db.deleteVoiceprint(id: updated[0].id)
        #expect(try db.fetchVoiceprints().isEmpty)
    }

    @Test func preMeetingBriefMatchesRecurringTitleAndSkipsEmptyOrFuture() {
        let now = Date.now
        let upcoming = CalendarMeeting(
            id: "ev1", title: "Weekly: Paveto Distribution Sync #12",
            start: now.addingTimeInterval(900), end: now.addingTimeInterval(2700), joinURL: nil)

        var older = Meeting.new(title: "Paveto Distribution", language: "en-US")
        older.createdAt = now.addingTimeInterval(-14 * 86_400)
        older.summary = "Old summary"

        var recent = Meeting.new(title: "Paveto Distribution Sync (Nov 25)", language: "en-US")
        recent.createdAt = now.addingTimeInterval(-7 * 86_400)
        recent.summary = "Shipped Spain pilot."
        recent.actionItemsJSON = ActionItem.encodeList([
            ActionItem(text: "Verify Mac setup", owner: "Brian", done: false),
            ActionItem(text: "Already done", owner: nil, done: true),
        ])

        var emptyFuture = Meeting.new(title: "Paveto Distribution Sync", language: "en-US")
        emptyFuture.createdAt = now.addingTimeInterval(3600)

        let brief = PreMeetingBrief.match(for: upcoming, in: [older, recent, emptyFuture])
        #expect(brief?.meeting.id == recent.id)
        #expect(brief?.preview == "Shipped Spain pilot.")
        #expect(brief?.openTasks.map(\.item.text) == ["Verify Mac setup"])
    }

    @Test func meetingExporterFormatsSRTVTTSlackNotionAndMixesAudio() async throws {
        var meeting = Meeting.new(title: "Pilot Review", language: "en-US")
        meeting.summary = "Approved phase one."
        meeting.actionItemsJSON = ActionItem.encodeList([
            ActionItem(text: "Send contract", owner: "Ana", done: false)
        ])
        let segs = [
            TranscriptSegment(
                id: "1", meetingID: meeting.id, channel: .mic, speaker: "Me",
                text: "Hello team", startSeconds: 1.25, endSeconds: 3.5, isFinal: true)
        ]

        let srt = MeetingExporter.srt(segments: segs)
        #expect(srt.contains("00:00:01,250 --> 00:00:03,500"))
        #expect(srt.contains("Me: Hello team"))

        let vtt = MeetingExporter.vtt(segments: segs)
        #expect(vtt.hasPrefix("WEBVTT\n"))
        #expect(vtt.contains("00:00:01.250 --> 00:00:03.500"))
        #expect(vtt.contains("<v Me>Hello team"))

        let slack = MeetingExporter.slack(meeting: meeting, folder: nil)
        #expect(slack.contains("*Pilot Review*"))
        #expect(slack.contains("☐ Send contract — _Ana_"))

        let notion = MeetingExporter.notion(meeting: meeting, segments: segs, folder: nil)
        #expect(notion.contains("> **Speakers:** Me"))
        #expect(notion.contains("- [ ] Send contract (`Ana`)"))

        // Verify two-channel AVFoundation mix produces a non-empty .m4a file.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-mix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let micURL = dir.appendingPathComponent("mic.m4a")
        let sysURL = dir.appendingPathComponent("system.m4a")
        let outURL = dir.appendingPathComponent("mixed.m4a")
        let fmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4_800)!
        buf.frameLength = 4_800
        for url in [micURL, sysURL] {
            let w = ChannelFileWriter(url: url, bitRate: 64_000, maxChannels: 1)
            w.write(buf, startSeconds: 0)
            w.close()
        }
        try await MeetingExporter.exportMixedAudio(
            micPath: micURL.path, systemPath: sysURL.path, to: outURL)
        let attrs = try FileManager.default.attributesOfItem(atPath: outURL.path)
        #expect((attrs[.size] as? Int64 ?? 0) > 0)
    }

    @Test func audioStorageInspectsAndPurgesOnlyOldReadyRecordings() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-storage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date.now
        var oldReady = Meeting.new(title: "Old", language: "en-US")
        oldReady.createdAt = now.addingTimeInterval(-60 * 86_400)
        oldReady.audioMicPath = root.appendingPathComponent("\(oldReady.id)/mic.m4a").path

        var freshReady = Meeting.new(title: "Fresh", language: "en-US")
        freshReady.createdAt = now.addingTimeInterval(-5 * 86_400)
        freshReady.audioMicPath = root.appendingPathComponent("\(freshReady.id)/mic.m4a").path

        for m in [oldReady, freshReady] {
            let dir = root.appendingPathComponent(m.id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 4096).write(to: dir.appendingPathComponent("mic.m4a"))
        }

        let before = AudioStorage.inspect(rootDirectory: root)
        #expect(before.meetingCount == 2)
        #expect(before.fileCount == 2)
        #expect(before.totalBytes >= 8192)

        let outcome = AudioStorage.purge(
            olderThanDays: 30,
            meetings: [oldReady, freshReady],
            activeMeetingID: nil,
            now: now,
            audioDirectoryForMeeting: { root.appendingPathComponent($0, isDirectory: true) })
        #expect(outcome.purgedIDs == [oldReady.id])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(oldReady.id).path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(freshReady.id).path))
    }

    @Test func askHistoryV12RoundTripLibrarySeparationAndCascadeDelete() throws {
        let db = try AppDatabase(writer: try DatabaseQueue())
        let meeting = Meeting.new(title: "Quarterly Sync", language: "en-US")
        try db.save(meeting)

        let ex1 = AskExchange(
            id: "m1",
            question: "What were the key pricing decisions?",
            answer: "Keep starter tier at $19 [1:20].",
            citations: [AskCitation(label: "1:20", seconds: 80, meetingID: nil, meetingTitle: nil)],
            isStreaming: false,
            elapsedSeconds: 2.3,
            providerID: "claude",
            error: nil)
        let ex2 = AskExchange(
            id: "m2",
            question: "Who owns rollout?",
            answer: "Ana owns Spain rollout.",
            citations: [],
            isStreaming: false,
            elapsedSeconds: 1.8,
            providerID: "claude",
            error: nil)

        let thread = try db.saveAskExchange(
            threadID: "t-meeting",
            scopeKey: AskThread.meetingScopeKey(meeting.id),
            meetingID: meeting.id,
            scopeTitle: meeting.title,
            exchange: ex1,
            providerID: "claude")
        #expect(thread.title == "What were the key pricing decisions?")

        _ = try db.saveAskExchange(
            threadID: "t-meeting",
            scopeKey: AskThread.meetingScopeKey(meeting.id),
            meetingID: meeting.id,
            scopeTitle: meeting.title,
            exchange: ex2,
            providerID: "claude")

        let messages = try db.fetchAskMessages(threadID: "t-meeting").map { $0.toExchange() }
        #expect(messages.map(\.id) == ["m1", "m2"])
        #expect(messages[0].citations.map(\.label) == ["1:20"])
        #expect(messages[0].providerID == "claude")
        #expect(try db.askMessageCount(forMeetingID: meeting.id) == 2)

        // Library thread stays isolated from meeting threads and survives meeting deletion.
        _ = try db.saveAskExchange(
            threadID: "t-lib",
            scopeKey: AskThread.libraryScopeKey(folderID: nil),
            meetingID: nil,
            scopeTitle: "All meetings",
            exchange: ex2,
            providerID: "grok")
        #expect(try db.fetchLibraryAskThreads().map(\.id) == ["t-lib"])

        try db.deleteMeeting(id: meeting.id)
        #expect(try db.fetchAskThreads(scopeKey: AskThread.meetingScopeKey(meeting.id)).isEmpty)
        #expect(try db.fetchAskMessages(threadID: "t-meeting").isEmpty)
        #expect(try db.fetchLibraryAskThreads().map(\.id) == ["t-lib"])

        try db.deleteAskThread(id: "t-lib")
        #expect(try db.fetchLibraryAskThreads().isEmpty)
    }

    @Test @MainActor func grokDisablesToolsAndElapsedClockFormatsCleanly() throws {
        let grok = try #require(LLMProviders.spec(id: "grok"))
        let toolsIdx = try #require(grok.arguments.firstIndex(of: "--tools"))
        #expect(grok.arguments[toolsIdx + 1] == "")

        #expect(ElapsedClockText.format(2.4) == "2.4s")
        #expect(ElapsedClockText.format(65.0) == "1m 05.0s")
    }

    @Test @MainActor func statusOverlayHostDisablesDynamicWindowSizingOptions() {
        let host = StatusOverlayHost(size: NSSize(width: 240, height: 80), bottomMargin: 40)
        host.ensurePanel(ignoresMouseEvents: true, initialAlpha: 0)
        host.show { AnyView(Text("Test")) }
        let hostingView = host.panel?.contentView as? NSHostingView<AnyView>
        #expect(hostingView != nil)
        #expect(hostingView?.sizingOptions == [])
        host.panel?.orderOut(nil)
        host.hide()
    }

    @Test func providerResolvedArgumentsApplyManualModelAndEffortOverrides() throws {
        let claude = try #require(LLMProviders.spec(id: "claude"))
        let cArgs = claude.resolvedArguments(streaming: true, fast: true, model: "opus", effort: .max).args
        #expect(cArgs.contains("--model"))
        #expect(cArgs[try #require(cArgs.firstIndex(of: "--model")) + 1] == "opus")
        #expect(cArgs[try #require(cArgs.firstIndex(of: "--effort")) + 1] == "max")

        // Explicit .auto uses the CLI's default effort even when fast == true.
        let cAuto = claude.resolvedArguments(streaming: true, fast: true, model: "default", effort: .auto).args
        #expect(!cAuto.contains("--model"))
        #expect(!cAuto.contains("--effort"))

        let codex = try #require(LLMProviders.spec(id: "codex"))
        let xArgs = codex.resolvedArguments(streaming: true, fast: false, model: "gpt-6.2-sol", effort: .xhigh).args
        #expect(xArgs.prefix(3) == ["exec", "-m", "gpt-6.2-sol"])
        #expect(xArgs.contains("model_reasoning_effort=\"xhigh\""))
        #expect(codex.fallbackArguments(model: "gpt-6.2-sol").prefix(3) == ["exec", "-m", "gpt-6.2-sol"])

        let gemini = try #require(LLMProviders.spec(id: "gemini"))
        let gArgs = gemini.resolvedArguments(streaming: true, fast: true, model: "pro", effort: .high).args
        #expect(gArgs.prefix(2) == ["-m", "pro"])
        #expect(gemini.supportedEfforts.isEmpty)

        let grok = try #require(LLMProviders.spec(id: "grok"))
        let kArgs = grok.resolvedArguments(streaming: true, fast: false, model: "grok-4.7", effort: .medium).args
        #expect(kArgs[try #require(kArgs.firstIndex(of: "-m")) + 1] == "grok-4.7")
        #expect(kArgs[try #require(kArgs.firstIndex(of: "--reasoning-effort")) + 1] == "medium")
        // Unsupported .max effort on grok is safely ignored.
        let kUnsupported = grok.resolvedArguments(streaming: true, fast: false, model: nil, effort: .max).args
        #expect(!kUnsupported.contains("--reasoning-effort"))
    }

    @Test func modelCatalogParsersHandleGrokAndCodexFormats() {
        let grokOutput = """
            You are logged in with cursor.com.

            Default model: grok-4.7

            Available models:
              - default
              * grok-4.7 (default)
              - grok-4.6
              - grok-4.7
              - claude-opus-5-5
            """
        #expect(LLMProviders.parseGrokModelsOutput(grokOutput) == ["grok-4.7", "grok-4.6", "claude-opus-5-5"])

        let codexJSON = Data("""
            {
              "models": [
                {"slug": "gpt-6.2-sol", "visibility": "list"},
                {"slug": "internal-hidden", "visibility": "hide"},
                {"slug": "codex-auto-review", "visibility": "list"},
                {"slug": "gpt-6.2-astra"},
                {"slug": "gpt-6.2-sol"}
              ]
            }
            """.utf8)
        #expect(LLMProviders.parseCodexModelsCache(codexJSON) == ["gpt-6.2-sol", "gpt-6.2-astra"])
    }

    @Test func askPreferencesRoundTripAndTimeoutScaling() throws {
        let suiteName = "granipa.test.askprefs.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AskPreferences.normalizedModel("  default ") == nil)
        #expect(AskPreferences.normalizedModel("  opus  ") == "opus")

        AskPreferences.setSavedModel("opus", for: "claude", defaults: defaults)
        AskPreferences.setSavedEffort(.xhigh, for: "claude", defaults: defaults)
        #expect(AskPreferences.savedModel(for: "claude", defaults: defaults) == "opus")
        #expect(AskPreferences.savedEffort(for: "claude", defaults: defaults) == .xhigh)
        #expect(AskPreferences.savedModel(for: "codex", defaults: defaults).isEmpty)

        // Gemini has no effort levels, so stored effort falls back to .auto.
        AskPreferences.setSavedEffort(.high, for: "gemini", defaults: defaults)
        #expect(AskPreferences.savedEffort(for: "gemini", defaults: defaults) == .auto)

        #expect(AskPreferences.recommendedTimeout(scope: .relevant, effort: .low) == 180)
        #expect(AskPreferences.recommendedTimeout(scope: .relevant, effort: .high) == 360)
        #expect(AskPreferences.recommendedTimeout(scope: .relevant, effort: .ultra) == 360)
        #expect(AskPreferences.recommendedTimeout(scope: .full, effort: .low) == 360)
    }

    @Test func codexSupportsUltrafastSpeedTierAndPreservesGpt62SolInCatalog() throws {
        let codex = try #require(LLMProviders.spec(id: "codex"))
        #expect(codex.supportedEfforts.contains(.max))
        #expect(codex.supportedEfforts.contains(.ultra))
        #expect(codex.supportedSpeedTiers(forModel: "gpt-6.2-sol") == [.auto, .standard, .fast, .ultrafast])
        #expect(codex.supportedSpeedTiers(forModel: nil) == [.auto, .standard, .fast, .ultrafast])
        #expect(codex.supportedSpeedTiers(forModel: "gpt-reserve") == [.auto, .standard, .fast])

        let ultraArgs = codex.resolvedArguments(
            streaming: true, fast: false, model: "gpt-6.2-sol", effort: .low, speedTier: .ultrafast
        ).args
        #expect(ultraArgs.prefix(3) == ["exec", "-m", "gpt-6.2-sol"])
        #expect(ultraArgs.contains("model_reasoning_effort=\"low\""))
        #expect(ultraArgs.contains("features.ultrafast_mode=true"))
        #expect(ultraArgs.contains("service_tier=\"ultrafast\""))

        let fastArgs = codex.resolvedArguments(
            streaming: true, fast: false, model: "gpt-6.2-sol", effort: .ultra, speedTier: .fast
        ).args
        #expect(fastArgs.contains("model_reasoning_effort=\"ultra\""))
        #expect(fastArgs.contains("features.fast_mode=true"))
        #expect(fastArgs.contains("service_tier=\"fast\""))

        let stdArgs = codex.resolvedArguments(
            streaming: true, fast: false, model: "gpt-6.2-sol", effort: .auto, speedTier: .standard
        ).args
        #expect(stdArgs.contains("service_tier=\"\""))

        let unsupportedTierArgs = codex.resolvedArguments(
            streaming: true, fast: false, model: "gpt-reserve", effort: .low, speedTier: .ultrafast
        ).args
        #expect(!unsupportedTierArgs.contains("service_tier=\"ultrafast\""))

        let claude = try #require(LLMProviders.spec(id: "claude"))
        #expect(claude.supportedSpeedTiers(forModel: "opus").isEmpty)

        // Merged catalog keeps gpt-6.2-sol at the front even when models_cache.json omits it.
        let merged = LLMProviders.mergeModelCatalog(
            presets: codex.defaultModelPresets,
            discovered: ["gpt-6.1-terra", "gpt-reserve", "gpt-6.1-sol"])
        #expect(merged.first == "gpt-6.2-sol")
        #expect(merged.contains("gpt-6.1-terra"))
        #expect(merged.contains("gpt-reserve"))

        let suiteName = "granipa.test.speedtier.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AskPreferences.setSavedSpeedTier(.ultrafast, for: "codex", defaults: defaults)
        #expect(AskPreferences.savedSpeedTier(for: "codex", model: "gpt-6.2-sol", defaults: defaults) == .ultrafast)
        #expect(AskPreferences.savedSpeedTier(for: "codex", model: "gpt-reserve", defaults: defaults) == .auto)
        #expect(AskPreferences.savedSpeedTier(for: "claude", model: "opus", defaults: defaults) == .auto)
    }

    @Test func longMeetingFullScopeSendsCompleteTranscriptNotesAndActionItems() {
        var meeting = Meeting.new(title: "Long EU funding sync", language: "es-ES")
        meeting.summary = "Aligned on Horizon Europe partnership."
        meeting.enhancedNotesMarkdown = "## Strategy\n- Joint consortium with Lambros."
        meeting.notesMarkdown = "Check deadline in Q2."
        meeting.actionItemsJSON = ActionItem.encodeList([
            ActionItem(text: "Draft EU funding brief", owner: "Lambros", done: false),
            ActionItem(text: "Share company profile", owner: "You", done: true),
        ])

        // ~85,000 chars simulates an ~82-minute meeting transcript.
        var segments: [TranscriptSegment] = []
        let filler = String(repeating: "discusion detallada sobre proyectos europeos y contactos ", count: 4)
        for i in 0..<340 {
            let marker: String
            switch i {
            case 0: marker = "OPENING_MARKER_ALPHA "
            case 170: marker = "MIDPOINT_MARKER_LAMBROS_GRANT "
            case 339: marker = "CLOSING_MARKER_OMEGA "
            default: marker = ""
            }
            segments.append(
                TranscriptSegment.new(
                    meetingID: meeting.id,
                    channel: i.isMultiple(of: 2) ? .mic : .system,
                    speaker: i.isMultiple(of: 2) ? "Me" : "Ana",
                    text: marker + filler,
                    startSeconds: Double(i * 15),
                    endSeconds: Double(i * 15 + 12),
                    isFinal: true))
        }

        let history = (1...7).map { n in
            AskExchange(
                id: "h\(n)", question: "Q\(n)", answer: "A\(n)",
                citations: [], isStreaming: false, error: nil)
        }

        let fullPrompt = MeetingAskService.buildMeetingPrompt(
            meeting: meeting,
            segments: segments,
            question: "Hazme un documento con todo lo hablado",
            history: history,
            fast: false,
            transcriptScope: .full)
        #expect(fullPrompt.contains("## Transcript (complete)"))
        #expect(fullPrompt.contains("OPENING_MARKER_ALPHA"))
        #expect(fullPrompt.contains("MIDPOINT_MARKER_LAMBROS_GRANT"))
        #expect(fullPrompt.contains("CLOSING_MARKER_OMEGA"))
        #expect(fullPrompt.contains("## AI Notes"))
        #expect(fullPrompt.contains("Joint consortium with Lambros"))
        #expect(fullPrompt.contains("## Action Items"))
        #expect(fullPrompt.contains("- [ ] Draft EU funding brief (Lambros)"))
        #expect(fullPrompt.contains("- [x] Share company profile (You)"))
        // Full scope keeps the last 6 prior turns (h2..h7, drops h1).
        #expect(!fullPrompt.contains("Q: Q1\n"))
        #expect(fullPrompt.contains("Q: Q2\n"))
        #expect(fullPrompt.contains("Q: Q7\n"))

        let partPrompt = MeetingAskService.buildMeetingPrompt(
            meeting: meeting,
            segments: segments,
            question: "Que se dijo de MIDPOINT_MARKER_LAMBROS_GRANT?",
            history: history,
            fast: true,
            transcriptScope: .relevant)
        #expect(partPrompt.contains("## Transcript (relevant excerpts —"))
        #expect(partPrompt.contains("MIDPOINT_MARKER_LAMBROS_GRANT"))
        #expect(partPrompt.contains("## AI Notes"))
        #expect(partPrompt.contains("## Action Items"))
        #expect(partPrompt.count < fullPrompt.count / 2)
        // Part scope keeps the last 3 prior turns (h5..h7, drops h4).
        #expect(!partPrompt.contains("Q: Q4\n"))
        #expect(partPrompt.contains("Q: Q5\n"))

        let libPrompt = MeetingAskService.buildLibraryPrompt(
            meetings: [meeting],
            excerptsByMeeting: [meeting.id: "[0:00] Me: sample excerpt"],
            scopeTitle: "All meetings",
            question: "Open tasks?",
            transcriptScope: .full)
        #expect(libPrompt.contains("Action items:"))
        #expect(libPrompt.contains("Draft EU funding brief"))
    }

    @Test func aiNotesEnhanceInheritsManualControlsAndAcceptsOneShotOverrides() throws {
        let suiteName = "granipa.test.enhanceprefs.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("codex", forKey: "llmProvider")
        defaults.set(false, forKey: AskPreferences.manualControlsKey)
        AskPreferences.setSavedModel("gpt-6.2-sol", for: "codex", defaults: defaults)
        AskPreferences.setSavedEffort(.low, for: "codex", defaults: defaults)
        AskPreferences.setSavedSpeedTier(.ultrafast, for: "codex", defaults: defaults)

        // With manual controls OFF, default AI Notes enhance uses CLI defaults in fast mode.
        let automatic = AskPreferences.resolvedEnhanceParameters(defaults: defaults)
        #expect(automatic.providerID == "codex")
        #expect(automatic.model == nil)
        #expect(automatic.effort == nil)
        #expect(automatic.speedTier == nil)
        #expect(automatic.fast == true)
        #expect(AskPreferences.activeProviderSummary(defaults: defaults) == "Codex")

        // With manual controls ON, AI Notes inherits saved model, effort, and Ultrafast tier.
        defaults.set(true, forKey: AskPreferences.manualControlsKey)
        let inherited = AskPreferences.resolvedEnhanceParameters(defaults: defaults)
        #expect(inherited.model == "gpt-6.2-sol")
        #expect(inherited.effort == .low)
        #expect(inherited.speedTier == .ultrafast)
        #expect(inherited.timeout == 180)
        #expect(
            AskPreferences.activeProviderSummary(defaults: defaults)
                == "Codex · gpt-6.2-sol · Low · Ultrafast")

        // One-shot regenerate override wins cleanly and scales timeout for high-latency effort.
        let oneShot = NotesEnhanceOptions(
            providerID: "claude",
            templateID: "1on1",
            model: "opus",
            effort: .max)
        let overridden = AskPreferences.resolvedEnhanceParameters(options: oneShot, defaults: defaults)
        #expect(overridden.providerID == "claude")
        #expect(overridden.model == "opus")
        #expect(overridden.effort == .max)
        #expect(overridden.speedTier == nil)
        #expect(overridden.timeout == 360)
        #expect(
            AskPreferences.activeProviderSummary(options: oneShot, defaults: defaults)
                == "Claude · opus · Max")
    }

    @Test func libraryPinnedMeetingsAllocateExpandedTranscriptBudgetWithoutAutoSearch() throws {
        let db = try AppDatabase(writer: try DatabaseQueue())
        let unpinnedKeywordMatch = Meeting.new(title: "Pricing Keyword Match", language: "en-US")
        let pinnedA = Meeting.new(title: "EU Horizon Kickoff", language: "es-ES")
        let pinnedB = Meeting.new(title: "Consortium Follow-up", language: "es-ES")
        for m in [unpinnedKeywordMatch, pinnedA, pinnedB] {
            try db.save(m)
        }

        // Put a 30k-char transcript in pinnedA (> normal 8k unpinned cap, < 196k pinned slot).
        let longChunk = String(repeating: "fondos europeos consorcio estrategia contactos ", count: 25)
        var segsA: [TranscriptSegment] = []
        for idx in 0..<28 {
            let prefix = idx == 27 ? "PINNED_TAIL_MARKER " : ""
            segsA.append(
                TranscriptSegment.new(
                    meetingID: pinnedA.id,
                    channel: .system,
                    speaker: "Lambros",
                    text: prefix + longChunk,
                    startSeconds: Double(idx * 20),
                    endSeconds: Double(idx * 20 + 18),
                    isFinal: true))
        }
        try db.saveSegments(segsA)
        try db.saveSegments([
            TranscriptSegment.new(
                meetingID: unpinnedKeywordMatch.id,
                channel: .mic,
                speaker: "Me",
                text: "Pricing tier enterprise discount",
                startSeconds: 0,
                endSeconds: 5,
                isFinal: true),
            TranscriptSegment.new(
                meetingID: pinnedB.id,
                channel: .mic,
                speaker: "Me",
                text: "PINNED_SECOND_MEETING_TEXT",
                startSeconds: 0,
                endSeconds: 6,
                isFinal: true),
        ])

        let (selected, excerpts) = MeetingAskService.gatherLibraryContext(
            question: "Pricing tier enterprise discount?",
            scopedMeetings: [unpinnedKeywordMatch, pinnedA, pinnedB],
            pinnedIDs: [pinnedA.id, pinnedB.id],
            limit: 8,
            full: true,
            database: db)

        #expect(selected.map(\.id) == [pinnedA.id, pinnedB.id])
        #expect(excerpts[unpinnedKeywordMatch.id] == nil)
        #expect(excerpts[pinnedA.id]?.contains("PINNED_TAIL_MARKER") == true)
        #expect(excerpts[pinnedB.id]?.contains("PINNED_SECOND_MEETING_TEXT") == true)

        let prompt = MeetingAskService.buildLibraryPrompt(
            meetings: selected,
            excerptsByMeeting: excerpts,
            scopeTitle: "All meetings",
            question: "Summarize both pinned meetings",
            transcriptScope: .full,
            pinned: true)
        #expect(prompt.contains("PINNED_TAIL_MARKER"))
        #expect(prompt.contains("PINNED_SECOND_MEETING_TEXT"))
    }

    @Test func askDeliverablesExtractCheckboxesBulletsOwnersAndStripCitations() {
        let checkboxMarkdown = """
            ## Action plan
            - [ ] **Lambros**: Draft EU funding brief with partner capabilities [12:34]
            - [x] Share company deck with consortium (Ana) [#1 04:15]
            - Plain bullet ignored when checkboxes exist
            """
        let fromCheckboxes = AskDeliverables.extractActionItems(from: checkboxMarkdown)
        #expect(fromCheckboxes.count == 2)
        #expect(fromCheckboxes[0].owner == "Lambros")
        #expect(fromCheckboxes[0].text == "Draft EU funding brief with partner capabilities")
        #expect(fromCheckboxes[0].done == nil)
        #expect(fromCheckboxes[1].owner == "Ana")
        #expect(fromCheckboxes[1].text == "Share company deck with consortium")
        #expect(fromCheckboxes[1].done == true)

        let bulletMarkdown = """
            Here are the follow-ups:
            - Next steps:
            1. Prepare Spain pilot budget before Friday (Brian) [08:10](granipa-cite://t/490)
            2. Note: verify Horizon deadline in Q2
            ```
            - Should ignore code block lines
            ```
            """
        let fromBullets = AskDeliverables.extractActionItems(from: bulletMarkdown)
        #expect(fromBullets.count == 2)
        #expect(fromBullets[0].owner == "Brian")
        #expect(fromBullets[0].text == "Prepare Spain pilot budget before Friday")
        // "Note" is a non-owner label, so it should not become an owner name.
        #expect(fromBullets[1].owner == nil)
        #expect(fromBullets[1].text == "Note: verify Horizon deadline in Q2")
    }

    @Test func transcriptWordLayoutMapsTimingsPreservesPunctuationAndBridgesCadence() throws {
        let text = "¿Qué tal, equipo? Revisamos el piloto hoy."
        let words: [TranscriptWord] = [
            TranscriptWord(text: "¿Qué", start: 10.0, end: 10.3),
            TranscriptWord(text: "tal,", start: 10.35, end: 10.7),
            TranscriptWord(text: "equipo?", start: 10.8, end: 11.3),
            TranscriptWord(text: "Revisamos", start: 12.0, end: 12.5),
            TranscriptWord(text: "el", start: 12.55, end: 12.7),
            TranscriptWord(text: "piloto", start: 12.75, end: 13.1),
            TranscriptWord(text: "hoy.", start: 13.15, end: 13.5),
        ]

        let mapped = TranscriptWordLayout.mapWords(words, in: text)
        #expect(mapped.count == 7)
        #expect(mapped.map { String(text[$0.range]) } == [
            "¿Qué", "tal,", "equipo?", "Revisamos", "el", "piloto", "hoy.",
        ])

        // Exact hit, short micro-gap bridge (10.72 is 20ms after "tal," before "equipo?" at 10.8),
        // and real pause clearance (11.65 sits in a 0.7s pause between "equipo?" and "Revisamos").
        #expect(TranscriptWordLayout.activeWordIndex(in: words, at: 10.15) == 0)
        #expect(TranscriptWordLayout.activeWordIndex(in: words, at: 10.72) == 1)
        #expect(TranscriptWordLayout.activeWordIndex(in: words, at: 11.65) == nil)
        #expect(TranscriptWordLayout.activeWordIndex(in: words, at: 12.9) == 5)
        #expect(TranscriptWordLayout.activeWordIndex(in: words, at: 20.0) == nil)

        let url = try #require(TranscriptWordLayout.seekURL(seconds: 12.75))
        #expect(url.absoluteString == "granipa-word://seek/12.750")
        #expect(TranscriptWordLayout.parseSeekSeconds(url) == 12.75)
    }
}
