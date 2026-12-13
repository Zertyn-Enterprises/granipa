import SwiftUI

struct FilesLibraryRow: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting
    let fileStatuses: [String: RecordingFileStatus]

    private struct FileLine {
        let label: String
        let missing: Bool
    }

    private func line(path: String?, channel: String) -> FileLine? {
        guard let path else { return nil }
        let status = fileStatuses[path]
        return FileLine(
            label: MeetingLibrary.fileLabel(path: path, channel: channel, status: status),
            missing: status == .missing)
    }

    private func trackLabels(_ lines: [FileLine]) -> some View {
        ForEach(lines.indices, id: \.self) { index in
            let line = lines[index]
            HStack(spacing: 5) {
                if line.missing {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 10.5))
                }
                Text(line.label).lineLimit(1)
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(line.missing ? Theme.statusFailed : Theme.textSecondary)
        }
    }

    var body: some View {
        let isLive = meeting.status == .recording
        let phase = app.pipelinePhase(for: meeting)
        let lines = [
            line(path: meeting.audioMicPath, channel: "Me"),
            line(path: meeting.audioSystemPath, channel: "Them"),
        ].compactMap { $0 }
        MeetingRowShell(
            meeting: meeting,
            fallbackIcon: "waveform",
            onOpen: { app.selectedMeetingID = meeting.id },
            middle: {
                if isLive {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.statusListening).frame(width: 5.5, height: 5.5)
                        Text("Recording…")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.statusListening)
                    }
                } else if !lines.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { trackLabels(lines) }
                        VStack(alignment: .leading, spacing: 4) { trackLabels(lines) }
                    }
                }
            },
            meta: LibraryMetaRow(
                status: isLive ? nil : (phase.isLive ? phase.label : nil),
                statusColor: phase.color,
                folder: app.folder(for: meeting)?.name,
                duration: MeetingLibrary.durationLabel(from: meeting.startedAt, to: meeting.endedAt)))
        .accessibilityLabel(isLive ? "\(meeting.title), Recording" : meeting.title)
        .accessibilityValue(isLive ? "" : lines.map(\.label).joined(separator: ", "))
    }
}
