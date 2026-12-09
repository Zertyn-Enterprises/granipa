import SwiftUI

/// Centered empty state aligned with `zertyn-ui`'s `EmptyState` anatomy.
struct EmptyStateView: View {
    let icon: String
    let title: String
    var message: String?
    var framed = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 42, height: 42)
                .background(Theme.fillSubtle, in: Circle())
                .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                .padding(.bottom, 2)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
            if let message, !message.isEmpty {
                Text(message)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
        }
        .padding(.horizontal, framed ? 24 : 0)
        .padding(.vertical, framed ? 42 : 0)
        .frame(maxWidth: .infinity)
        .background {
            if framed {
                RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
                    .fill(Theme.surfaceCard.opacity(0.6))
            }
        }
        .overlay {
            if framed {
                RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
                    .stroke(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .allowsHitTesting(false)
            }
        }
    }
}
