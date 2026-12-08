import SwiftUI

struct FilesLibraryRow: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting
    let fileStatuses: [String: RecordingFileStatus]

    private var fileLines: [String] {
        [
            meeting.audioMicPath.map {
                MeetingLibrary.fileLabel(path: $0, channel: "Me", status: fileStatuses[$0])
            },
            meeting.audioSystemPath.map {
                MeetingLibrary.fileLabel(path: $0, channel: "Them", status: fileStatuses[$0])
            },
        ].compactMap { $0 }
    }

    var body: some View {
        let isLive = meeting.status == .recording
        let phase = app.pipelinePhase(for: meeting)
        let lines = fileLines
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
                    HStack(spacing: 12) {
                        ForEach(lines.indices, id: \.self) { index in
                            let line = lines[index]
                            let isMissing = line.contains("missing")
                            HStack(spacing: 5) {
                                if isMissing {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.system(size: 10.5))
                                }
                                Text(line).lineLimit(1)
                            }
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(isMissing ? Theme.statusFailed : Theme.textSecondary)
                        }
                    }
                }
            },
            meta: LibraryMetaRow(
                status: isLive ? nil : (phase.isLive ? phase.label : nil),
                statusColor: phase.color,
                folder: app.folder(for: meeting)?.name,
                duration: MeetingLibrary.durationLabel(from: meeting.startedAt, to: meeting.endedAt)))
        .accessibilityLabel(isLive ? "\(meeting.title), Recording" : meeting.title)
    }
}
