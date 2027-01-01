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
            .disabled(app.recordBlocked != nil)
            Text(app.recordBlocked ?? "Nothing recorded in this meeting yet.")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textTertiary)
            Spacer()
        }
    }
}

struct LevelMeter: View {
    let label: String
    let symbol: String
    let level: Float
    let warning: String?

    var body: some View {
        let signal = warning == nil ? WaveformGain.display(level) : 0
        HStack(spacing: 6) {
            Image(systemName: warning == nil ? symbol : "exclamationmark.triangle.fill")
                .foregroundStyle(warning == nil ? Theme.textSecondary : Theme.statusFailed)
            Text(label).foregroundStyle(Theme.textPrimary)
            Canvas { context, size in
                let count = 10
                let step = size.width / CGFloat(count)
                for index in 0..<count {
                    let rect = CGRect(x: CGFloat(index) * step, y: 0, width: step - 1.5, height: size.height)
                    let lit = Float(index) < signal * Float(count)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.2),
                                 with: .color(lit ? Theme.statusDone : Theme.strokeStrong))
                }
            }
            .frame(width: 42, height: 11)
        }
        .font(.system(size: 12, weight: .medium))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label + " level")
        .accessibilityValue(warning ?? signal.formatted(.percent.precision(.fractionLength(0))))
    }
}
