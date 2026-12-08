import SwiftUI

struct RecordingBar: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting

    var body: some View {
        HStack(spacing: 12) {
            Button {
                app.startRecording(meetingID: meeting.id)
            } label: {
                Label("Record", systemImage: "record.circle")
                    .font(.system(size: 13, weight: .semibold))
            }
            .granipaPrimaryControl()
            .disabled(app.recorder.isBusy)
            Spacer()
        }
    }
}

struct LevelMeter: View {
    let label: String
    let level: Float

    var body: some View {
        let clamped: CGFloat = level.isFinite ? CGFloat(max(0, min(level * 300, 60))) : 0
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fillSubtle)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Theme.statusDone, Theme.statusDone.opacity(0.85)],
                            startPoint: .leading,
                            endPoint: .trailing))
                    .frame(width: clamped)
            }
            .frame(width: 60, height: 5.5)
        }
    }
}
