import AVFoundation
import CoreGraphics
import Foundation
import GRDB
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

    @Test func tasksFilterMatchesMeetingsWithActionItems() {
        var withTasks = Meeting.new(title: "Has tasks", language: "en-US")
        withTasks.actionItemsJSON = ActionItem.encodeList([ActionItem(text: "Ship", owner: nil, done: false)])
        let withoutTasks = Meeting.new(title: "Empty", language: "en-US")
        #expect(
            MeetingLibrary.shown(in: [withTasks, withoutTasks], filter: .tasks, folderID: nil)
                .map(\.id) == [withTasks.id])
    }
}
