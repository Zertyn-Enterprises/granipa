import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

enum Theme {
    // Pinned by ThemeTests.
    static let bgHex: UInt32 = 0x141617
    static let bgSidebarHex: UInt32 = 0x17191A
    static let cardHex: UInt32 = 0x1E2123
    static let accentHex: UInt32 = 0xF05423
    static let accentGlowOpacity = 0.4
    static let titleSize: CGFloat = 32
    static let sectionSize: CGFloat = 16

    static let card = Color(hex: cardHex)

    // Neutral dark surface hierarchy aligned with zertyn-ui (shadcn new-york dark).
    static let canvasBg = Color(hex: 0x0D0E10)
    static let sidebarBg = Color(hex: 0x121316)
    static let inspectorBg = Color(hex: 0x111214)
    static let surfaceInput = Color(hex: 0x121316)
    static let surfaceRecessed = surfaceInput
    static let surfaceCard = Color(hex: 0x17181C)
    static let cardElevated = Color(hex: 0x1E2025)
    static let cardHover = Color.white.opacity(0.04)
    static let fillSubtle = Color.white.opacity(0.06)
    static let fillHover = Color.white.opacity(0.045)

    static let border = Color.white.opacity(0.09)
    static let borderSubtle = Color.white.opacity(0.058)
    static let borderHover = Color.white.opacity(0.17)
    static let borderFocus = Color.white.opacity(0.32)
    static let strokeStrong = Color.white.opacity(0.15)
    static let overlayStroke = Color.white.opacity(0.14)
    static let surfaceShadow = Color.black.opacity(0.42)

    // Primary accent reserved for primary CTAs, active tabs, progress, and brand mark.
    static let accent = Color(hex: accentHex)
    static let accentLight = Color(hex: 0xF57B51)
    static let accentSoft = accent.opacity(0.12)
    static let accentBorder = accent.opacity(0.34)

    static let textPrimary = Color.white.opacity(0.95)
    static let textSecondary = Color.white.opacity(0.65)
    static let textTertiary = Color.white.opacity(0.42)

    // High-contrast semantic status tokens matching zertyn-ui status-tokens (dark).
    static let channelMe = Color(hex: 0x60A5FA)
    static let statusListening = Color(hex: 0xF87171)
    static let statusProcessing = Color(hex: 0x60A5FA)
    static let statusDone = Color(hex: 0x34D399)
    static let statusLoading = Color(hex: 0xFBBF24)
    static let statusFailed = Color(hex: 0xFBBF24)

    // Single cohesive typeface family (SF Pro).
    static let titleFont = Font.system(size: titleSize, weight: .bold, design: .default)
    static let pageTitleFont = Font.system(size: 24, weight: .bold, design: .default)
    static let meetingTitleFont = Font.system(size: 24, weight: .bold, design: .default)
    static let sectionFont = Font.system(size: sectionSize, weight: .semibold, design: .default)
    static let maxReadableWidth: CGFloat = 860
    static let maxReadingColumnWidth: CGFloat = 720
    static let controlHeight: CGFloat = 30

    static let spaceM: CGFloat = 12
    static let spaceL: CGFloat = 16
    static let spaceXL: CGFloat = 24

    static let radiusS: CGFloat = 8
    static let radiusM: CGFloat = 12
    static let radiusL: CGFloat = 16
    static let radiusOverlay: CGFloat = 24

    static let fontSmall = Font.caption2
    static let fontCaption = Font.caption
    static let fontBody = Font.callout

    static let motionFast: TimeInterval = 0.08
    static let motionNormal: TimeInterval = 0.15

    // Tactile easing & spring physics mirrored from zertyn-ui (gated on reduceMotion).
    static let easeOutCurve = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.22)
    static let springPress = Animation.interpolatingSpring(mass: 0.6, stiffness: 500, damping: 30)
    static let springSwap = Animation.interpolatingSpring(mass: 0.55, stiffness: 460, damping: 30)
    static let springLayout = Animation.interpolatingSpring(mass: 0.6, stiffness: 360, damping: 32)

    // Desaturated tones for speaker differentiation and folder dots.
    private static let avatarPalette: [Color] = [
        Color(hex: 0x8E7D5B), Color(hex: 0xA86E51), Color(hex: 0x5E8572),
        Color(hex: 0x7B6FA6), Color(hex: 0x557E99), Color(hex: 0xA06161),
    ]

    static func avatarColor(for key: String) -> Color {
        let hash = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7FFF_FFFF }
        return avatarPalette[hash % avatarPalette.count]
    }

    static func dayHeader(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

struct CardStyle: ViewModifier {
    var cornerRadius: CGFloat = Theme.radiusM
    var elevated = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(elevated ? Theme.cardElevated : Theme.surfaceCard, in: shape)
            .overlay(
                shape
                    .stroke(elevated ? Theme.strokeStrong : Theme.border, lineWidth: 1)
                    .allowsHitTesting(false))
            .shadow(
                color: elevated ? Theme.surfaceShadow : .clear,
                radius: elevated ? 16 : 0,
                y: elevated ? 6 : 0)
    }
}

struct ToolbarControlModifier: ViewModifier {
    var active = false
    var cornerRadius: CGFloat = Theme.radiusS

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
            .tint(Theme.textPrimary)
            .padding(.horizontal, 10)
            .frame(minHeight: Theme.controlHeight)
            .background(active ? Color.white.opacity(0.08) : Theme.surfaceInput, in: shape)
            .overlay(
                shape
                    .stroke(active ? Theme.borderHover : Theme.border, lineWidth: 1)
                    .allowsHitTesting(false))
    }
}

extension View {
    func card(cornerRadius: CGFloat = Theme.radiusM, elevated: Bool = false) -> some View {
        modifier(CardStyle(cornerRadius: cornerRadius, elevated: elevated))
    }

    func recessedDeck(cornerRadius: CGFloat = Theme.radiusM) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(Theme.surfaceInput, in: shape)
            .overlay(
                shape
                    .stroke(Theme.border, lineWidth: 1)
                    .allowsHitTesting(false))
    }

    /// Unified neutral control chrome for toolbar menus, filters, and pickers.
    /// Explicitly overrides `.tint` so macOS 26 borderless menus never leak orange.
    func toolbarControl(active: Bool = false, cornerRadius: CGFloat = Theme.radiusS) -> some View {
        modifier(ToolbarControlModifier(active: active, cornerRadius: cornerRadius))
    }
}

struct HoverHighlight: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    var cornerRadius: CGFloat = Theme.radiusS
    var strokeOnHover = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .overlay {
                if hovering {
                    shape
                        .fill(Theme.cardHover)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if hovering && strokeOnHover {
                    shape
                        .stroke(Theme.borderHover, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .animation(
                reduceMotion ? nil : .easeOut(duration: Theme.motionFast), value: hovering)
            .onHover { hovering = $0 }
    }
}

struct PressFadeButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.80 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.992 : 1)
            .animation(
                reduceMotion ? nil : Theme.springPress,
                value: configuration.isPressed)
    }
}

struct GranipaPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        configuration.label
            .foregroundStyle(.white.opacity(isEnabled ? 0.98 : 0.65))
            .padding(.horizontal, 14)
            .padding(.vertical, 6.5)
            .background(
                Theme.accent.opacity(fillOpacity(pressed: configuration.isPressed)),
                in: shape)
            .overlay {
                if hovering && isEnabled && !configuration.isPressed {
                    shape.fill(Color.white.opacity(0.08)).allowsHitTesting(false)
                }
            }
            .overlay {
                shape
                    .stroke(Color.white.opacity(isEnabled ? 0.14 : 0.06), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(
                reduceMotion ? nil : Theme.springPress,
                value: configuration.isPressed)
            .animation(
                reduceMotion ? nil : .easeOut(duration: Theme.motionFast),
                value: hovering)
            .onHover { hovering = $0 }
    }

    private func fillOpacity(pressed: Bool) -> Double {
        if !isEnabled { return 0.42 }
        return pressed ? 0.85 : 1
    }
}

struct GranipaSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        configuration.label
            .foregroundStyle(Theme.textPrimary.opacity(isEnabled ? 0.92 : 0.45))
            .padding(.horizontal, 13)
            .padding(.vertical, 6.5)
            .background(
                hovering && isEnabled ? Color.white.opacity(0.095) : Theme.fillSubtle,
                in: shape)
            .overlay(
                shape
                    .stroke(
                        hovering && isEnabled ? Theme.borderHover : Theme.border,
                        lineWidth: 1)
                    .allowsHitTesting(false))
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(
                reduceMotion ? nil : Theme.springPress,
                value: configuration.isPressed)
            .animation(
                reduceMotion ? nil : .easeOut(duration: Theme.motionFast),
                value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverHighlight(
        cornerRadius: CGFloat = Theme.radiusS,
        strokeOnHover: Bool = false
    ) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius, strokeOnHover: strokeOnHover))
    }

    func granipaPrimaryControl() -> some View {
        buttonStyle(GranipaPrimaryButtonStyle())
    }

    func granipaSecondaryControl() -> some View {
        buttonStyle(GranipaSecondaryButtonStyle())
    }

    func granipaAskControl() -> some View {
        buttonStyle(GranipaAskButtonStyle())
    }
}

/// Prominent yet restrained spotlight pill for primary "Ask" triggers.
struct GranipaAskButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        configuration.label
            .foregroundStyle(Theme.textPrimary.opacity(isEnabled ? 0.96 : 0.45))
            .padding(.horizontal, 13)
            .padding(.vertical, 6.5)
            .background(
                hovering && isEnabled ? Color(hex: 0x24262C) : Theme.cardElevated,
                in: shape)
            .overlay(
                shape
                    .stroke(
                        hovering && isEnabled
                            ? Theme.accent.opacity(0.52)
                            : Theme.accent.opacity(0.30),
                        lineWidth: 1)
                    .allowsHitTesting(false))
            .opacity(configuration.isPressed ? 0.84 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : Theme.springPress, value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: Theme.motionFast), value: hovering)
            .onHover { hovering = $0 }
    }
}

/// Quiet day group heading separating chronological rows in Home & Dictation.
struct DaySectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            Text("\(count)")
                .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
            Rectangle()
                .fill(Theme.borderSubtle)
                .frame(height: 1)
        }
    }
}

/// Minimal shortcut hint (`⌘K`, `⌘,`).
struct KeycapBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                Color.white.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Muted flat monogram avatar (low-saturation tint, no glossy gradient).
struct AvatarView: View {
    let letterSource: String?
    var fallbackIcon = "doc.text"
    var size: CGFloat = 34

    private var normalizedSource: String? {
        guard let trimmed = letterSource?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    var body: some View {
        let source = normalizedSource
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        let baseColor = source.map { Theme.avatarColor(for: $0) }
        shape
            .fill(baseColor.map { $0.opacity(0.18) } ?? Color.white.opacity(0.05))
            .frame(width: size, height: size)
            .overlay {
                shape
                    .stroke(
                        baseColor.map { $0.opacity(0.28) } ?? Theme.border,
                        lineWidth: 1)
            }
            .overlay {
                if let source, let first = source.first {
                    Text(String(first).uppercased())
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary.opacity(0.88))
                } else {
                    Image(systemName: fallbackIcon)
                        .font(.system(size: size * 0.39, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
    }
}
