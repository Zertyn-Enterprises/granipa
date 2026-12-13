import SwiftUI

/// Shared title + actions row so Home and Dictation share leading x, type,
/// and control height. A subtitle, when present, sits under that row.
struct DestinationChrome<Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 16) {
                Text(title)
                    .font(Theme.titleFont)
                    .tracking(-0.6)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .frame(minWidth: 112, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                actions()
                    .layoutPriority(1)
            }
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

struct DestinationHeader: View {
    @Environment(AppState.self) private var app
    let title: String
    var onAsk: (() -> Void)? = nil

    var body: some View {
        DestinationChrome(title: title) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if let onAsk { askButton(labeled: true, action: onAsk) }
                    quickNoteButton(labeled: true)
                    recordButton(labeled: true)
                }
                HStack(spacing: 8) {
                    if let onAsk { askButton(labeled: false, action: onAsk) }
                    quickNoteButton(labeled: false)
                    recordButton(labeled: true)
                }
                HStack(spacing: 8) {
                    if let onAsk { askButton(labeled: false, action: onAsk) }
                    quickNoteButton(labeled: false)
                    recordButton(labeled: false)
                }
            }
        }
    }

    private func askButton(labeled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.accentLight)
                if labeled {
                    Text("Ask")
                        .font(.system(size: 13, weight: .medium))
                }
            }
        }
        .granipaAskControl()
        .help("Ask across meetings (⌘J)")
        .accessibilityLabel("Ask AI")
    }

    private func quickNoteButton(labeled: Bool) -> some View {
        Button {
            app.newNote(projectID: app.selectedFolderID)
        } label: {
            if labeled {
                Label("Quick note", systemImage: "plus")
                    .font(.system(size: 13, weight: .medium))
            } else {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
            }
        }
        .granipaSecondaryControl()
        .help("Quick note")
        .accessibilityLabel("Quick note")
    }

    private func recordButton(labeled: Bool) -> some View {
        Button {
            app.startRecording()
        } label: {
            if labeled {
                Label(
                    app.recorder.isBusy ? "Recording…" : "Record",
                    systemImage: "record.circle"
                )
                .font(.system(size: 13, weight: .semibold))
            } else {
                Image(systemName: "record.circle")
                    .font(.system(size: 13, weight: .semibold))
            }
        }
        .granipaPrimaryControl()
        .disabled(app.recorder.isBusy)
        .help(app.recorder.isBusy ? "Recording" : "Record")
        .accessibilityLabel(app.recorder.isBusy ? "Recording" : "Record")
    }
}
