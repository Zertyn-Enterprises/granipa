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
                    .lineLimit(2)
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
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
