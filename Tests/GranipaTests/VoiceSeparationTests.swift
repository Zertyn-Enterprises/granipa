import CoreML
import FluidAudio
import Foundation
import GRDB
import Synchronization
import Testing

@testable import Granipa

@Suite struct VoiceSeparationTests {
    // MARK: - Speech without the silence around it

    private func line(_ words: [(String, Double, Double)], speaker: String = "Them") -> TranscriptSegment {
        TranscriptSegment.new(
            meetingID: "m", channel: .system, speaker: speaker,
            text: words.map(\.0).joined(separator: " "),
            startSeconds: words.first?.1 ?? 0, endSeconds: words.last?.2 ?? 0, isFinal: true,
            words: words.map { TranscriptWord(text: $0.0, start: $0.1, end: $0.2) })
    }

    @Test func speechTimelineKeepsOnlyTheWordsAndMapsBack() {
        let timeline = SpeechTimeline(
            segments: [line([("one", 10, 11), ("two", 11.1, 12)]), line([("three", 60, 61)])],
            recordingDuration: 61.05)
        #expect(timeline.ranges.count == 2)
        #expect(abs(timeline.ranges[0].lowerBound - 9.85) < 1e-9)
        #expect(abs(timeline.ranges[0].upperBound - 12.15) < 1e-9)
        #expect(abs(timeline.ranges[1].lowerBound - 59.85) < 1e-9)
        #expect(timeline.ranges[1].upperBound == 61.05)
        #expect(abs(timeline.duration - 3.5) < 1e-9)
        #expect(abs(timeline.meetingTime(at: 0.15, opening: true) - 10) < 1e-9)
        #expect(abs(timeline.meetingTime(at: 2.45, opening: true) - 60) < 1e-9)
        // At the seam a span closes before the silence and opens after it.
        #expect(abs(timeline.meetingTime(at: 2.2999999, opening: false) - 12.15) < 1e-3)
        #expect(abs(timeline.meetingTime(at: 2.3000001, opening: true) - 59.85) < 1e-3)
    }

    @Test func speechTimelineFallsBackToTheLineWithoutWordTimings() {
        var untimed = line([("one", 5, 6)])
        untimed.words = nil
        let timeline = SpeechTimeline(segments: [untimed], recordingDuration: 100)
        #expect(timeline.ranges.count == 1)
        #expect(abs(timeline.duration - 1.3) < 1e-9)
        #expect(SpeechTimeline(segments: [], recordingDuration: 100).ranges.isEmpty)
    }

    @Test func speechSourceReadsAcrossTheSeams() throws {
        let recording = ArrayAudioSampleSource(samples: (0..<1000).map(Float.init))
        // At 10 Hz: samples 98–121 and 598–611.
        let timeline = SpeechTimeline(
            segments: [line([("one", 10, 12)]), line([("two", 60, 61)])], recordingDuration: 100)
        let speech = SpeechSampleSource(recording: recording, timeline: timeline, sampleRate: 10)
        let expected = (98..<121).map(Float.init) + (598..<611).map(Float.init)
        #expect(speech.sampleCount == expected.count)
        var all = [Float](repeating: -1, count: expected.count + 3)
        try all.withUnsafeMutableBufferPointer {
            try speech.copySamples(into: $0.baseAddress!, offset: 0, count: expected.count + 3)
        }
        #expect(all == expected + [0, 0, 0])
        for offset in 0..<expected.count {
            var window = [Float](repeating: -1, count: 5)
            try window.withUnsafeMutableBufferPointer {
                try speech.copySamples(into: $0.baseAddress!, offset: offset, count: 5)
            }
            #expect(window == Array((expected + [0, 0, 0, 0, 0])[offset..<offset + 5]))
        }
    }

    // MARK: - From the diarizer's clusters to people

    private func sample(_ cluster: String, _ start: Double, _ end: Double, _ vector: [Float]) -> VoiceSample {
        VoiceSample(cluster: cluster, start: start, end: end, embedding: vector)
    }

    @Test func clustersOfOneVoiceJoinAndDifferentVoicesDoNot() {
        // S1 and S3 are 0.8 alike; S2 is 0.6 like either.
        let voices = VoiceGrouping.voices(
            spans: [
                SpeakerSpan(speakerID: "S2", start: 0, end: 20),
                SpeakerSpan(speakerID: "S1", start: 20, end: 40),
                SpeakerSpan(speakerID: "S3", start: 40, end: 60),
            ],
            samples: [
                sample("S2", 0, 20, [0.6, 0, 0.8]), sample("S1", 20, 40, [1, 0, 0]),
                sample("S3", 40, 60, [0.8, 0.6, 0]),
            ])
        #expect(voices.map(\.id) == ["1", "2"])
        #expect(voices[0].spans == [SpeakerSpan(speakerID: "1", start: 0, end: 20)])
        #expect(voices[1].spans == [SpeakerSpan(speakerID: "2", start: 20, end: 60)])
    }

    @Test func aPassingVoiceIsNobody() {
        let samples = [sample("S1", 0, 20, [1, 0]), sample("S2", 20, 25, [0, 1])]
        let spans = [
            SpeakerSpan(speakerID: "S1", start: 0, end: 20), SpeakerSpan(speakerID: "S2", start: 20, end: 25),
        ]
        let voices = VoiceGrouping.voices(spans: spans, samples: samples)
        #expect(voices.map(\.id) == ["1", nil])
        #expect(
            voices.flatMap(\.spans) == [
                SpeakerSpan(speakerID: "1", start: 0, end: 20), SpeakerSpan(speakerID: nil, start: 20, end: 25),
            ])
        // Nor does it take its words with it into the other's name.
        let mixed = line([("Mine,", 1, 10), ("mine.", 10, 19), ("Not", 20.5, 22), ("mine.", 22, 24)])
        let result = SpeakerMapping.relabel(segments: [mixed], spans: voices.flatMap(\.spans))
        #expect(result.map(\.speaker) == ["Speaker 1", "Them"])
        #expect(result.map(\.text) == ["Mine, mine.", "Not mine."])
        // Unless nobody speaks for longer in the whole call.
        let short = VoiceGrouping.voices(spans: [spans[1]], samples: [samples[1]], firstNumber: 4)
        #expect(short.map(\.id) == ["4"])
    }

    @Test func speechNeverComparedWithAVoiceIsNotGivenToOne() {
        // The diarizer files what it could not compare under its first cluster.
        let voices = VoiceGrouping.voices(
            spans: [SpeakerSpan(speakerID: "S1", start: 0, end: 50)],
            samples: [sample("S1", 0, 20, [1, 0]), sample("S1", 30, 50, [1, 0])])
        #expect(
            voices.flatMap(\.spans) == [
                SpeakerSpan(speakerID: "1", start: 0, end: 20), SpeakerSpan(speakerID: "1", start: 30, end: 50),
            ])
    }

    // MARK: - Saving without undoing what someone typed meanwhile

    @Test func savingSplitsLinesButKeepsTheOnesRenamedMeanwhile() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Invented", language: "en-US")
        try db.save(meeting)
        var lines = (0..<3).map { index in
            line([("Hello.", Double(index) * 10, Double(index) * 10 + 1), ("Goodbye.", Double(index) * 10 + 2, Double(index) * 10 + 3)])
        }
        for index in lines.indices {
            lines[index].meetingID = meeting.id
            try db.save(lines[index])
        }
        let relabeled = SpeakerMapping.relabel(
            segments: lines,
            spans: (0..<3).flatMap { index in
                [
                    SpeakerSpan(speakerID: "1", start: Double(index) * 10, end: Double(index) * 10 + 1.5),
                    SpeakerSpan(speakerID: "2", start: Double(index) * 10 + 1.5, end: Double(index) * 10 + 4),
                ]
            })
        #expect(relabeled.count == 6)
        // Someone names the second line while the voices are being told apart.
        var renamed = lines[1]
        renamed.speaker = "Nora"
        try db.save(renamed)

        try DiarizationService.persistPreservingManualEdits(
            meetingID: meeting.id, original: lines, relabeled: relabeled, database: db)

        let saved = try db.fetchSegments(meetingID: meeting.id)
        #expect(saved.map(\.speaker) == ["Speaker 1", "Speaker 2", "Nora", "Speaker 1", "Speaker 2"])
        #expect(saved.map(\.text).joined(separator: " ") == lines.map(\.text).joined(separator: " "))
        #expect(saved[2] == renamed)
    }

    @Test func whatFailedIsLoggedWithoutQuotingTheMeeting() {
        let quoted = DiarizationService.errorKind(LLMError.nonZeroExit(1, "Nora said the budget is closed"))
        #expect(quoted == "LLMError.nonZeroExit")
        #expect(DiarizationService.errorKind(LLMError.emptyOutput) == "LLMError")
        let missing = DiarizationService.errorKind(CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "/Nora"]))
        #expect(!missing.contains("Nora"))
    }

    // MARK: - Recovering when hardware accelerators fail under load

    @Test func hardwareFailureFallsBackToCPUAndSucceeds() async throws {
        var attempted: [MLComputeUnits] = []
        let result = try await DiarizationService.runWithComputeFallback(
            load: { $0 },
            process: { units in
                attempted.append(units)
                if units != .cpuOnly {
                    throw OfflineDiarizationError.processingFailed("accelerator timeout")
                }
                return ["Speaker 1", "Speaker 2"]
            })
        #expect(attempted == [.cpuAndNeuralEngine, .cpuOnly])
        #expect(result == ["Speaker 1", "Speaker 2"])
    }

    @Test func cancellationStopsImmediatelyWithoutRetrying() async {
        var attempted: [MLComputeUnits] = []
        var repairCalls = 0
        do {
            _ = try await DiarizationService.runWithComputeFallback(
                load: { units -> MLComputeUnits in
                    attempted.append(units)
                    throw CancellationError()
                },
                repairCache: {
                    repairCalls += 1
                },
                process: { _ in 1 })
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            #expect(attempted == [.cpuAndNeuralEngine])
            #expect(repairCalls == 0)
        } catch {
            Issue.record("unexpected error: \(error)")
        }

        let cancelledTask = Task<[MLComputeUnits], any Error> {
            var seen: [MLComputeUnits] = []
            _ = try await DiarizationService.runWithComputeFallback(
                load: { units -> MLComputeUnits in
                    seen.append(units)
                    return units
                },
                process: { _ in 1 })
            return seen
        }
        cancelledTask.cancel()
        do {
            let seen = try await cancelledTask.value
            #expect(seen.isEmpty)
        } catch is CancellationError {
            // Expected when cancellation fires before the first attempt.
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func separationFailureDoesNotTriggerRepairCache() async {
        var attempted: [MLComputeUnits] = []
        var repairCalls = 0
        do {
            _ = try await DiarizationService.runWithComputeFallback(
                load: { $0 },
                repairCache: {
                    repairCalls += 1
                },
                process: { units -> Int in
                    attempted.append(units)
                    throw OfflineDiarizationError.processingFailed("unavailable on \(units.rawValue)")
                })
            Issue.record("expected error when every compute unit fails")
        } catch is OfflineDiarizationError {
            #expect(attempted == [.cpuAndNeuralEngine, .cpuOnly])
            #expect(repairCalls == 0)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func damagedPLDAParametersPurgeRepairAndReloadWithoutGPU() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("diarizer-corrupt-plda-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent(Repo.diarizer.folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let pldaURL = repoDir.appendingPathComponent(ModelNames.OfflineDiarizer.pldaParameters)
        try Data("{corrupt".utf8).write(to: pldaURL)
        let validEncoded = VoiceprintMath.encode([1.5, -2.25]).base64EncodedString()
        let validJSON = #"{"tensors":{"psi":{"data_base64":"\#(validEncoded)"}}}"#

        var attempted: [MLComputeUnits] = []
        var repairCalls = 0
        let psi = try await DiarizationService.runWithComputeFallback(
            load: { units -> [Double] in
                attempted.append(units)
                return try DiarizationService.loadPLDAPsi(from: pldaURL)
            },
            repairCache: {
                repairCalls += 1
                DownloadUtils.clearModelCache(forRepo: .diarizer, directory: tempRoot)
                #expect(!FileManager.default.fileExists(atPath: repoDir.path))
                try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
                try Data(validJSON.utf8).write(to: pldaURL)
            },
            process: { $0 })

        #expect(repairCalls == 1)
        #expect(attempted == [.cpuAndNeuralEngine, .cpuOnly, .cpuAndNeuralEngine])
        #expect(!attempted.contains(.all))
        #expect(!attempted.contains(.cpuAndGPU))
        #expect(psi == [1.5, -2.25])
    }

    @Test func voicesPurgesDamagedPLDAParametersCacheOfflineWithoutTouchingNetwork() async throws {
        let previousOffline = DownloadUtils.enforceOffline
        DownloadUtils.enforceOffline = true
        defer { DownloadUtils.enforceOffline = previousOffline }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("diarizer-damaged-plda-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent(Repo.diarizer.folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Every expected path exists on disk (so initial install check passes),
        // while `plda-parameters.json` is damaged.
        for name in [
            ModelNames.OfflineDiarizer.segmentationPath,
            ModelNames.OfflineDiarizer.embeddingPath,
            ModelNames.OfflineDiarizer.fbankPath,
            ModelNames.OfflineDiarizer.pldaRhoPath,
        ] {
            let bundle = repoDir.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        }
        let pldaURL = repoDir.appendingPathComponent(ModelNames.OfflineDiarizer.pldaParameters)
        try Data("{corrupt".utf8).write(to: pldaURL)

        let audioURL = tempRoot.appendingPathComponent("sample.wav")
        try writeSilentWAV(to: audioURL)

        let seg = line([("Hello", 0.1, 0.9)])
        do {
            _ = try await DiarizationService.voices(
                audioURL: audioURL, segments: [seg], modelsDirectory: tempRoot)
            Issue.record("expected offline network error after cache purge")
        } catch let error as DownloadUtils.OfflineError {
            guard case .networkDisabled = error else {
                Issue.record("expected OfflineError.networkDisabled, got \(error)")
                return
            }
        }

        // The damaged cache must have been discarded so the next online run
        // downloads fresh parameters instead of failing forever.
        #expect(!FileManager.default.fileExists(atPath: pldaURL.path))
        #expect(!FileManager.default.fileExists(atPath: repoDir.path))
    }

    @Test func voicesPurgesDamagedModelBundleCacheOfflineWithoutTouchingNetwork() async throws {
        let previousOffline = DownloadUtils.enforceOffline
        DownloadUtils.enforceOffline = true
        defer { DownloadUtils.enforceOffline = previousOffline }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("diarizer-damaged-bundle-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent(Repo.diarizer.folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Valid PLDA parameters, but corrupt CoreML bundles.
        for name in [
            ModelNames.OfflineDiarizer.segmentationPath,
            ModelNames.OfflineDiarizer.embeddingPath,
            ModelNames.OfflineDiarizer.fbankPath,
            ModelNames.OfflineDiarizer.pldaRhoPath,
        ] {
            let bundle = repoDir.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data("corrupt".utf8).write(to: bundle.appendingPathComponent("model.mil"))
        }
        let validEncoded = VoiceprintMath.encode([1.5, -2.25]).base64EncodedString()
        try Data(#"{"tensors":{"psi":{"data_base64":"\#(validEncoded)"}}}"#.utf8).write(
            to: repoDir.appendingPathComponent(ModelNames.OfflineDiarizer.pldaParameters))

        let audioURL = tempRoot.appendingPathComponent("sample.wav")
        try writeSilentWAV(to: audioURL)

        let seg = line([("Hello", 0.1, 0.9)])
        do {
            _ = try await DiarizationService.voices(
                audioURL: audioURL, segments: [seg], modelsDirectory: tempRoot)
            Issue.record("expected offline network error after cache purge")
        } catch let error as DownloadUtils.OfflineError {
            guard case .networkDisabled = error else {
                Issue.record("expected OfflineError.networkDisabled, got \(error)")
                return
            }
        }

        #expect(!FileManager.default.fileExists(atPath: repoDir.path))
    }

    @Test func diarizeRecoversFromAcceleratorFailureAndLabelsMeeting() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Standup", language: "en-US")
        try db.save(meeting)
        var firstLine = line([("Good", 1, 2), ("morning.", 2, 3)])
        firstLine.meetingID = meeting.id
        var secondLine = line([("Ready", 10, 11), ("now.", 11, 12)])
        secondLine.meetingID = meeting.id
        try db.saveSegments([firstLine, secondLine])
        try db.enrollVoiceprint(name: "Nora", vector: [1, 0, 0])

        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("diarize-fallback-\(UUID().uuidString).m4a")
        try Data([0]).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        let attempted = Mutex<[MLComputeUnits]>([])
        try await DiarizationService.diarize(
            meetingID: meeting.id,
            audioSystemPath: audioURL.path,
            database: db,
            nameInferenceProviderID: nil,
            extractVoices: { units, _, _, firstNumber in
                attempted.withLock { $0.append(units) }
                if units != .cpuOnly {
                    throw OfflineDiarizationError.processingFailed("GPU/ANE busy")
                }
                return [
                    Voice(
                        id: "\(firstNumber)",
                        embedding: [1, 0, 0],
                        spans: [SpeakerSpan(speakerID: "\(firstNumber)", start: 0, end: 5)]),
                    Voice(
                        id: "\(firstNumber + 1)",
                        embedding: [0, 1, 0],
                        spans: [SpeakerSpan(speakerID: "\(firstNumber + 1)", start: 8, end: 15)]),
                ]
            })

        #expect(attempted.withLock { $0 } == [.cpuAndNeuralEngine, .cpuOnly])
        let saved = try db.fetchSegments(meetingID: meeting.id)
        #expect(saved.map(\.speaker) == ["Nora", "Speaker 2"])
    }

    @Test func diarizeLeavesTranscriptIntactWhenEveryComputeUnitFails() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Fallback Exhausted", language: "en-US")
        try db.save(meeting)
        var seg = line([("Still", 1, 2), ("saved.", 2, 3)])
        seg.meetingID = meeting.id
        try db.save(seg)

        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("diarize-exhausted-\(UUID().uuidString).m4a")
        try Data([0]).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        let attempted = Mutex<[MLComputeUnits]>([])
        do {
            try await DiarizationService.diarize(
                meetingID: meeting.id,
                audioSystemPath: audioURL.path,
                database: db,
                nameInferenceProviderID: nil,
                extractVoices: { units, _, _, _ in
                    attempted.withLock { $0.append(units) }
                    throw OfflineDiarizationError.processingFailed("unavailable")
                })
            Issue.record("expected error when every compute unit fails")
        } catch is OfflineDiarizationError {
            #expect(attempted.withLock { $0 } == [.cpuAndNeuralEngine, .cpuOnly])
        }

        let saved = try db.fetchSegments(meetingID: meeting.id)
        #expect(saved == [seg])
    }

    @Test func diarizeStopsCleanlyWhenMeetingIsDeletedMidRun() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Deleted", language: "en-US")
        try db.save(meeting)
        var seg = line([("Hello", 1, 2)])
        seg.meetingID = meeting.id
        try db.save(seg)

        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("diarize-deleted-\(UUID().uuidString).m4a")
        try Data([0]).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        try await DiarizationService.diarize(
            meetingID: meeting.id,
            audioSystemPath: audioURL.path,
            database: db,
            nameInferenceProviderID: nil,
            extractVoices: { _, _, _, firstNumber in
                try db.deleteMeeting(id: meeting.id)
                return [
                    Voice(
                        id: "\(firstNumber)",
                        embedding: [1, 0, 0],
                        spans: [SpeakerSpan(speakerID: "\(firstNumber)", start: 0, end: 5)]),
                ]
            })

        #expect(try db.fetchMeeting(id: meeting.id) == nil)
        #expect(try db.fetchSegments(meetingID: meeting.id).isEmpty)
    }

    @Test func loadPLDAPsiDecodesTensorAndRejectsInvalidJSON() throws {
        let dir = FileManager.default.temporaryDirectory
        let validURL = dir.appendingPathComponent("plda-valid-\(UUID().uuidString).json")
        let invalidURL = dir.appendingPathComponent("plda-invalid-\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: validURL)
            try? FileManager.default.removeItem(at: invalidURL)
        }

        let encoded = VoiceprintMath.encode([1.5, -2.25]).base64EncodedString()
        let json = #"{"tensors":{"psi":{"data_base64":"\#(encoded)"}}}"#
        try Data(json.utf8).write(to: validURL)
        #expect(try DiarizationService.loadPLDAPsi(from: validURL) == [1.5, -2.25])

        try Data(#"{"tensors":{"psi":{"data_base64":""}}}"#.utf8).write(to: invalidURL)
        #expect(throws: OfflineDiarizationError.self) {
            _ = try DiarizationService.loadPLDAPsi(from: invalidURL)
        }
    }

    private func writeSilentWAV(to url: URL, sampleRate: UInt32 = 16_000, samples: UInt32 = 16_000) throws {
        let dataBytes = samples * 2
        var wav = Data()
        func appendLE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        appendLE(36 + dataBytes)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(16)
        appendLE16(1)
        appendLE16(1)
        appendLE(sampleRate)
        appendLE(sampleRate * 2)
        appendLE16(2)
        appendLE16(16)
        wav.append(contentsOf: "data".utf8)
        appendLE(dataBytes)
        wav.append(Data(count: Int(dataBytes)))
        try wav.write(to: url)
    }
}
