import SwiftUI

/// One line to ask the AI from wherever the person already is.
struct AskBar: View {
    let placeholder: String
    var starters: [String] = []
    let onAsk: (String) -> Void

    @State private var question = ""
    @FocusState private var focused: Bool

    private var trimmed: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accentLight)
                    .accessibilityHidden(true)
                TextField(placeholder, text: $question)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14.5))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($focused)
                    .onSubmit { send(trimmed) }
                Button { send(trimmed) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(trimmed.isEmpty ? Theme.textTertiary : .white)
                        .frame(width: 28, height: 28)
                        .background(trimmed.isEmpty ? Theme.fillSubtle : Theme.accent, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PressFadeButtonStyle())
                .disabled(trimmed.isEmpty)
                .help(trimmed.isEmpty ? "Write a question first" : "Ask AI")
                .accessibilityLabel("Send question")
            }
            .padding(.leading, 16)
            .padding(.trailing, 9)
            .frame(height: 48)
            .background(Theme.cardElevated, in: Capsule(style: .circular))
            .overlay(
                Capsule(style: .circular)
                    .strokeBorder(focused ? Theme.accent.opacity(0.7) : Theme.accentBorder, lineWidth: 1)
                    .allowsHitTesting(false))
            .contentShape(Capsule())
            .onTapGesture { focused = true }

            if !starters.isEmpty {
                ViewThatFits(in: .horizontal) {
                    chips(starters)
                    chips(Array(starters.prefix(2)))
                    chips(Array(starters.prefix(1)))
                }
                .padding(.leading, 4)
            }
        }
    }

    private func chips(_ texts: [String]) -> some View {
        HStack(spacing: 8) {
            ForEach(texts, id: \.self) { text in
                Button(text) { send(text) }
                    .buttonStyle(PressFadeButtonStyle())
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .overlay(Capsule(style: .circular).strokeBorder(Theme.border, lineWidth: 1).allowsHitTesting(false))
                    .hoverHighlight(cornerRadius: 14)
            }
        }
    }

    private func send(_ text: String) {
        guard !text.isEmpty else { return }
        question = ""
        onAsk(text)
    }
}
