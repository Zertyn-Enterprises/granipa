import SwiftUI

struct FilesLibraryRow: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting
    let fileStatuses: [String: RecordingFileStatus]

    private var isLive: Bool { meeting.status == .recording }
    private var folder: Folder? { app.folder(for: meeting) }
    private var phase: MeetingPipelinePhase { app.pipelinePhase(for: meeting) }

    private var fileLines: [String] {
        var lines: [String] = []
        if let path = meeting.audioMicPath {
            lines.append(
                MeetingLibrary.fileLabel(
                    path: path, channel: "Me", status: fileStatuses[path]))
        }
        if let path = meeting.audioSystemPath {
            lines.append(
                MeetingLibrary.fileLabel(
                    path: path, channel: "Them", status: fileStatuses[path]))
        }
        return lines
    }

    var body: some View {
        let lines = fileLines
        Button {
            app.selectedMeetingID = meeting.id
        } label: {
            HStack(alignment: .top, spacing: 12) {
                AvatarView(letterSource: meeting.title, fallbackIcon: "waveform", size: 34)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center, spacing: 10) {
                        Text(meeting.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(meeting.createdAt, format: .dateTime.hour().minute())
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .frame(height: 20)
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
                                    Text(line)
                                        .lineLimit(1)
                                }
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(
                                    isMissing ? Theme.statusFailed : Theme.textSecondary)
                            }
                        }
                    }
                    LibraryMetaRow(
                        status: isLive ? nil : (phase.isLive ? phase.label : nil),
                        statusColor: phase.color,
                        folder: folder?.name,
                        duration: MeetingLibrary.durationLabel(
                            from: meeting.startedAt, to: meeting.endedAt),
                        date: meeting.createdAt)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: 0)
        .contextMenu {
            MeetingRowContextMenu(meeting: meeting)
        }
        .accessibilityLabel(isLive ? "\(meeting.title), Recording" : meeting.title)
    }
}
