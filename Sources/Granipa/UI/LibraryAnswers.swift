import Foundation

/// Questions more than one screen asks. Each is answered once, here, so the
/// button, the shortcut and the search row can never disagree.

/// What Ask AI covers from where the person is: one project, or everything.
struct AskScope {
    let folder: Folder?
    private let library: [Meeting]

    init(folder: Folder?, library: [Meeting]) {
        self.folder = folder
        self.library = library
    }

    var meetings: [Meeting] {
        guard let folder else { return library }
        return library.filter { $0.folderID == folder.id }
    }

    /// Nil when there is something to ask about.
    var blocked: String? {
        if let folder {
            return library.contains { $0.folderID == folder.id }
                ? nil : "This project has no meetings or notes yet"
        }
        return library.isEmpty ? "Record a meeting or write a note first" : nil
    }

    var label: String { folder == nil ? "Ask AI" : "Ask AI in this project" }

    var help: String {
        blocked ?? "Ask about \(folder.map { "the meetings in \($0.name)" } ?? "all your meetings") (⌘J)"
    }
}

enum RecordedAudio {
    /// Whether Transcribe can do anything with this track: it opens, and the
    /// transcriber does not skip it. The same track has to pass both.
    static func canTranscribe(_ url: URL) -> Bool {
        FileMeetingTranscriber.hasAudioToTranscribe(at: url)
            && (MeetingWaveform.duration(url: url) ?? 0) > 0
    }
}

extension Meeting {
    /// Nobody has written this meeting yet: no summary and no notes.
    var lacksWrittenNotes: Bool {
        !hasEnhancedNotes && summary?.contains { !$0.isWhitespace } != true
    }
}

extension AppState {
    var selectedFolder: Folder? {
        selectedFolderID.flatMap { id in folders.first { $0.id == id } }
    }

    var askScope: AskScope { AskScope(folder: selectedFolder, library: meetings) }

    /// Nil when a recording can start now.
    var recordBlocked: String? {
        recorder.isBusy ? "A recording is already in progress" : nil
    }
}
