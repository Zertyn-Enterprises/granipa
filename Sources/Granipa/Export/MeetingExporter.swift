import AVFoundation
import AppKit
import Foundation
import UniformTypeIdentifiers

enum MeetingExporter {
    enum AudioExportError: LocalizedError {
        case noAudioFiles
        case noAudioTracks
        case exportSessionUnavailable

        var errorDescription: String? {
            switch self {
            case .noAudioFiles: "No audio files are saved for this meeting."
            case .noAudioTracks: "Could not read audio tracks from this recording."
            case .exportSessionUnavailable: "Unable to create an M4A export session."
            }
        }
    }

    static func markdown(meeting: Meeting, segments: [TranscriptSegment], folder: Folder?) -> String {
        var parts: [String] = ["# \(meeting.title)", metadataLine(meeting: meeting, folder: folder)]
        appendNotes(meeting: meeting, to: &parts)
        let items = ActionItem.decodeList(from: meeting.actionItemsJSON)
        if !items.isEmpty {
            let list = items
                .map { "- [\($0.done == true ? "x" : " ")] \($0.text)\($0.owner.map { " — \($0)" } ?? "")" }
                .joined(separator: "\n")
            parts.append("## Action items\n\n\(list)")
        }
        if let draft = meeting.emailDraft, !draft.isEmpty {
            parts.append("## Follow-up email draft\n\n\(draft)")
        }
        if !segments.isEmpty {
            parts.append("## Transcript\n\n\(EnhancementService.transcriptText(segments: segments))")
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// Formats final transcript segments as SubRip (`.srt`).
    static func srt(segments: [TranscriptSegment]) -> String {
        let cues = sortedNonEmpty(segments)
        return cues.enumerated().map { idx, seg in
            let start = max(0, seg.startSeconds.isFinite ? seg.startSeconds : 0)
            let rawEnd = seg.endSeconds.isFinite ? seg.endSeconds : start + 1
            let end = max(start + 0.2, rawEnd)
            let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(idx + 1)\n\(subtitleTimestamp(start, decimal: ",")) --> \(subtitleTimestamp(end, decimal: ","))\n\(seg.speaker): \(text)"
        }.joined(separator: "\n\n") + (cues.isEmpty ? "" : "\n")
    }

    /// Formats final transcript segments as WebVTT (`.vtt`).
    static func vtt(segments: [TranscriptSegment]) -> String {
        let cues = sortedNonEmpty(segments)
        var body = "WEBVTT\n"
        guard !cues.isEmpty else { return body }
        body += "\n" + cues.map { seg in
            let start = max(0, seg.startSeconds.isFinite ? seg.startSeconds : 0)
            let rawEnd = seg.endSeconds.isFinite ? seg.endSeconds : start + 1
            let end = max(start + 0.2, rawEnd)
            let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(subtitleTimestamp(start, decimal: ".")) --> \(subtitleTimestamp(end, decimal: "."))\n<v \(seg.speaker)>\(text)"
        }.joined(separator: "\n\n") + "\n"
        return body
    }

    /// Concise Slack `mrkdwn` recap ready to paste into a channel or DM.
    static func slack(meeting: Meeting, folder: Folder?) -> String {
        var lines: [String] = ["*\(meeting.title)*", "_\(metadataLine(meeting: meeting, folder: folder))_"]
        if let summary = meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            lines.append("\n*Summary*\n\(summary)")
        }
        let notes = (meeting.enhancedNotesMarkdown ?? meeting.notesMarkdown)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty {
            let converted = notes
                .split(whereSeparator: \.isNewline)
                .map { raw -> String in
                    let t = raw.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("#") {
                        let heading = t.drop(while: { $0 == "#" || $0 == " " })
                        return "*\(heading)*"
                    }
                    if t.hasPrefix("- ") || t.hasPrefix("* ") {
                        return "• \(t.dropFirst(2))"
                    }
                    return t.replacingOccurrences(of: "**", with: "*")
                }
                .joined(separator: "\n")
            lines.append("\n*Notes*\n\(converted)")
        }
        let items = ActionItem.decodeList(from: meeting.actionItemsJSON)
        if !items.isEmpty {
            let bullets = items.map { item -> String in
                let box = item.done == true ? "☑" : "☐"
                let owner = item.owner.map { " — _\($0)_" } ?? ""
                return "\(box) \(item.text)\(owner)"
            }.joined(separator: "\n")
            lines.append("\n*Action items*\n\(bullets)")
        }
        return lines.joined(separator: "\n")
    }

    /// Clean Markdown with a metadata callout tailored for Notion / Obsidian paste.
    static func notion(meeting: Meeting, segments: [TranscriptSegment], folder: Folder?) -> String {
        var callout = ["> **Date:** \(meeting.createdAt.formatted(date: .long, time: .shortened))"]
        if let folder {
            callout.append("> **Folder:** \(folder.team.map { "\($0) / " } ?? "")\(folder.name)")
        }
        let speakers = Set(segments.map(\.speaker)).sorted()
        if !speakers.isEmpty {
            callout.append("> **Speakers:** \(speakers.joined(separator: ", "))")
        }
        var parts: [String] = ["# \(meeting.title)", callout.joined(separator: "\n")]
        appendNotes(meeting: meeting, to: &parts)
        let items = ActionItem.decodeList(from: meeting.actionItemsJSON)
        if !items.isEmpty {
            let list = items
                .map { "- [\($0.done == true ? "x" : " ")] \($0.text)\($0.owner.map { " (`\($0)`)" } ?? "")" }
                .joined(separator: "\n")
            parts.append("## Action items\n\n\(list)")
        }
        if !segments.isEmpty {
            parts.append("## Transcript\n\n\(EnhancementService.transcriptText(segments: segments))")
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    static func suggestedFileName(for meeting: Meeting, fileExtension: String = "md") -> String {
        let joined = meeting.title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let safe = String(joined.drop(while: { $0 == "." }))
            .trimmingCharacters(in: .whitespaces)
        return "\(safe.isEmpty ? "Meeting" : safe).\(fileExtension)"
    }

    /// Mixes microphone and system `.m4a` tracks into a single `.m4a` file off the main actor.
    /// When only one channel file exists, copies it directly without re-encoding.
    static func exportMixedAudio(
        micPath: String?,
        systemPath: String?,
        to destinationURL: URL
    ) async throws {
        let fm = FileManager.default
        let existing = [micPath, systemPath]
            .compactMap { $0 }
            .filter { fm.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        guard !existing.isEmpty else { throw AudioExportError.noAudioFiles }

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        if existing.count == 1 {
            try fm.copyItem(at: existing[0], to: destinationURL)
            return
        }

        let composition = AVMutableComposition()
        var addedTracks = 0
        for url in existing {
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let duration = try await asset.load(.duration)
            guard let sourceTrack = tracks.first,
                duration.isNumeric,
                duration > .zero,
                let compTrack = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            try compTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: duration),
                of: sourceTrack,
                at: .zero)
            addedTracks += 1
        }
        guard addedTracks > 0 else { throw AudioExportError.noAudioTracks }

        guard let session = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetAppleM4A)
        else { throw AudioExportError.exportSessionUnavailable }

        try await session.export(to: destinationURL, as: .m4a)
    }

    @MainActor
    static func exportViaSavePanel(meeting: Meeting, database: AppDatabase, folder: Folder?) {
        exportTextViaSavePanel(meeting: meeting, fileExtension: "md", database: database) { segments in
            markdown(meeting: meeting, segments: segments, folder: folder)
        }
    }

    @MainActor
    static func exportSubtitlesViaSavePanel(
        meeting: Meeting,
        database: AppDatabase,
        format: String
    ) {
        let ext = format == "vtt" ? "vtt" : "srt"
        exportTextViaSavePanel(meeting: meeting, fileExtension: ext, database: database) { segments in
            ext == "vtt" ? vtt(segments: segments) : srt(segments: segments)
        }
    }

    @MainActor
    static func exportAudioViaSavePanel(meeting: Meeting) {
        guard meeting.audioMicPath != nil || meeting.audioSystemPath != nil else {
            ToastController.shared.show("No audio saved for this meeting", style: .warning)
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFileName(for: meeting, fileExtension: "m4a")
        panel.allowedContentTypes = [.mpeg4Audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let mic = meeting.audioMicPath
        let sys = meeting.audioSystemPath
        ToastController.shared.show("Exporting audio…")
        Task.detached(priority: .userInitiated) {
            do {
                try await exportMixedAudio(micPath: mic, systemPath: sys, to: url)
                await MainActor.run { ToastController.shared.show("Audio exported") }
            } catch {
                await MainActor.run {
                    ToastController.shared.show(
                        "Audio export failed: \(error.localizedDescription)", style: .warning)
                }
            }
        }
    }

    @MainActor
    static func copyTranscript(meeting: Meeting, database: AppDatabase) {
        let meetingID = meeting.id
        Task.detached(priority: .userInitiated) {
            let segments = (try? database.fetchSegments(meetingID: meetingID, finalOnly: true, includeWords: false)) ?? []
            let text = EnhancementService.transcriptText(segments: segments)
            await MainActor.run {
                guard !text.isEmpty else {
                    ToastController.shared.show("No transcript to copy", style: .warning)
                    return
                }
                copyToPasteboard(text, toast: "Transcript copied")
            }
        }
    }

    @MainActor
    static func copyForSlack(meeting: Meeting, folder: Folder?) {
        copyToPasteboard(slack(meeting: meeting, folder: folder), toast: "Copied for Slack")
    }

    @MainActor
    static func copyForNotion(meeting: Meeting, database: AppDatabase, folder: Folder?) {
        let meetingID = meeting.id
        Task.detached(priority: .userInitiated) {
            let segments = (try? database.fetchSegments(meetingID: meetingID, finalOnly: true, includeWords: false)) ?? []
            let text = notion(meeting: meeting, segments: segments, folder: folder)
            await MainActor.run { copyToPasteboard(text, toast: "Copied for Notion") }
        }
    }

    @MainActor
    static func copyToPasteboard(_ text: String, toast: String? = nil) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        if let toast { ToastController.shared.show(toast) }
    }

    /// Saves a generated Markdown deliverable (e.g. an Ask AI brief or proposal) to disk.
    @MainActor
    static func exportMarkdownDeliverable(suggestedTitle: String, markdown: String) {
        let cleaned = suggestedTitle
            .replacingOccurrences(of: #"[/\\:*?"<>|]"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = cleaned.isEmpty ? "Granipa-Brief" : String(cleaned.prefix(64))
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(stem).md"
        if let type = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let body = markdown.hasSuffix("\n") ? markdown : markdown + "\n"
        do {
            try body.write(to: url, atomically: true, encoding: .utf8)
            ToastController.shared.show("Saved \(url.lastPathComponent)")
        } catch {
            ToastController.shared.show(
                "Save failed: \(error.localizedDescription)", style: .warning)
        }
    }

    @MainActor
    private static func exportTextViaSavePanel(
        meeting: Meeting,
        fileExtension: String,
        database: AppDatabase,
        render: @escaping @Sendable ([TranscriptSegment]) -> String
    ) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFileName(for: meeting, fileExtension: fileExtension)
        if let type = UTType(filenameExtension: fileExtension) {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let meetingID = meeting.id
        Task.detached(priority: .userInitiated) {
            let segments = (try? database.fetchSegments(meetingID: meetingID, finalOnly: true, includeWords: false)) ?? []
            let content = render(segments)
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                await MainActor.run { ToastController.shared.show("Exported") }
            } catch {
                await MainActor.run {
                    ToastController.shared.show(
                        "Export failed: \(error.localizedDescription)", style: .warning)
                }
            }
        }
    }

    private static func metadataLine(meeting: Meeting, folder: Folder?) -> String {
        var meta = meeting.createdAt.formatted(date: .long, time: .shortened)
        if let folder {
            meta += " · \(folder.team.map { "\($0) / " } ?? "")\(folder.name)"
        }
        return meta
    }

    private static func appendNotes(meeting: Meeting, to parts: inout [String]) {
        if let summary = meeting.summary, !summary.isEmpty {
            parts.append("## Summary\n\n\(summary)")
        }
        if let notes = meeting.enhancedNotesMarkdown, !notes.isEmpty {
            parts.append("## Notes\n\n\(notes)")
        } else if !meeting.notesMarkdown.isEmpty {
            parts.append("## Notes\n\n\(meeting.notesMarkdown)")
        }
    }

    private static func sortedNonEmpty(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        segments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.startSeconds < $1.startSeconds }
    }

    private static func subtitleTimestamp(_ seconds: Double, decimal: String) -> String {
        let totalMillis = max(0, Int((seconds * 1000).rounded()))
        let hours = totalMillis / 3_600_000
        let minutes = (totalMillis % 3_600_000) / 60_000
        let secs = (totalMillis % 60_000) / 1000
        let millis = totalMillis % 1000
        return String(format: "%02d:%02d:%02d%@%03d", hours, minutes, secs, decimal, millis)
    }
}
