import Foundation
import Testing

@testable import Granipa

/// One answer per question, whoever asks it.
@Suite struct LibraryAnswersTests {
    private func folder(_ id: String) -> Folder {
        Folder(id: id, name: id, team: nil, position: 0)
    }

    @Test func askIsBlockedOnlyWhereThereIsNothingToAsk() {
        var filed = Meeting.new(title: "Filed", language: "en-US")
        filed.folderID = "full"
        let library = [filed, Meeting.new(title: "Loose", language: "en-US")]

        #expect(AskScope(folder: nil, library: []).blocked != nil)
        let all = AskScope(folder: nil, library: library)
        #expect(all.blocked == nil && all.meetings.count == 2)

        let full = AskScope(folder: folder("full"), library: library)
        #expect(full.blocked == nil && full.meetings.map(\.id) == [filed.id])
        #expect(full.help.contains("full") && full.label != all.label)

        let empty = AskScope(folder: folder("empty"), library: library)
        #expect(empty.blocked != nil && empty.meetings.isEmpty)
        #expect(empty.help == empty.blocked)
    }

    /// The button with the shortcut, the search row and the sheet must read
    /// the shared answer instead of working it out again.
    @Test func everyAskEntryReadsTheSharedAnswer() throws {
        for name in ["SidebarView", "HomeView", "MainWindow"] {
            #expect(try source("Sources/Granipa/UI/\(name).swift").contains("app.askScope"))
        }
        #expect(try source("Sources/Granipa/UI/HomeView.swift").contains("if searching, canAsk {"))
    }

    @Test func aTrackHasToOpenAndBeAcceptedByTheTranscriber() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-answers.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ name: String, _ data: Data) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
        let good = try write("good.wav", wav(frames: 16_000))
        let short = try write("short.wav", wav(frames: 200))
        let broken = try write("broken.wav", Data(repeating: 7, count: 8_192))

        #expect(RecordedAudio.canTranscribe(good))
        // Opens, but the transcriber skips it.
        #expect((MeetingWaveform.duration(url: short) ?? 0) > 0)
        #expect(!RecordedAudio.canTranscribe(short))
        // The transcriber would take it, but it does not open.
        #expect(FileMeetingTranscriber.hasAudioToTranscribe(at: broken))
        #expect(!RecordedAudio.canTranscribe(broken))
        // Half a yes from each track is not a yes.
        #expect(![short, broken].contains(where: RecordedAudio.canTranscribe))
        #expect(!RecordedAudio.canTranscribe(dir.appendingPathComponent("gone.wav")))
    }

    @Test func aSummaryAloneCountsAsWritten() {
        var meeting = Meeting.new(title: "Any", language: "en-US")
        #expect(meeting.lacksWrittenNotes)
        meeting.summary = " \n"
        #expect(meeting.lacksWrittenNotes)
        meeting.summary = "Done."
        #expect(!meeting.lacksWrittenNotes)
        meeting.summary = nil
        meeting.enhancedNotesMarkdown = "- Done"
        #expect(!meeting.lacksWrittenNotes)
    }

    /// 16 kHz mono 16-bit silence.
    private func wav(frames: Int) -> Data {
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let size = UInt32(frames * 2)
        data.append(Data("RIFF".utf8))
        add(36 + size)
        data.append(Data("WAVEfmt ".utf8))
        add(UInt32(16))
        add(UInt16(1))
        add(UInt16(1))
        add(UInt32(16_000))
        add(UInt32(32_000))
        add(UInt16(2))
        add(UInt16(16))
        data.append(Data("data".utf8))
        add(size)
        data.append(Data(count: Int(size)))
        return data
    }

    private func source(_ path: String) throws -> String {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)
    }
}
