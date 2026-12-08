import AppKit
import SwiftUI

/// Runs a detached unit of work while forwarding structured cancellation.
enum TaskSupport {
    static func runDetached<T: Sendable>(
        priority: TaskPriority = .utility,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let task = Task.detached(priority: priority, operation: operation)
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func runDetached<T: Sendable>(
        priority: TaskPriority = .utility,
        operation: @escaping @Sendable () async -> T
    ) async -> T {
        let task = Task.detached(priority: priority, operation: operation)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

/// Thin horizontal progress indicator replacing ad-hoc GeometryReader capsules.
struct ThinProgressBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let progress: Double
    var tint: Color = Theme.accent
    var trackColor: Color = Color.white.opacity(0.06)
    var height: CGFloat = 2.5
    var minWidth: CGFloat = 4

    var body: some View {
        let clamped = progress.isFinite ? min(max(progress, 0), 1) : 0
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(trackColor)
                if clamped > 0 {
                    Capsule(style: .continuous)
                        .fill(tint)
                        .frame(width: max(minWidth, geo.size.width * CGFloat(clamped)))
                        .animation(reduceMotion ? nil : Theme.easeOutCurve, value: clamped)
                }
            }
        }
        .frame(height: height)
    }
}

/// Restrained inline notice banner shared across Home, Detail, Ask, and Settings.
struct InlineNoticeBanner: View {
    enum Tone { case neutral, warning, success, info }

    var tone: Tone = .warning
    var icon: String? = "exclamationmark.triangle"
    let text: String
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    private var tint: Color {
        switch tone {
        case .neutral: Theme.textSecondary
        case .warning: Theme.statusFailed
        case .success: Theme.statusDone
        case .info: Theme.statusProcessing
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
        HStack(alignment: .center, spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(tint)
            }
            Text(text)
                .font(.system(size: 12))
                .lineSpacing(2)
                .foregroundStyle(tone == .neutral ? Theme.textSecondary : tint.opacity(0.95))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let actionTitle, let onAction {
                Button(actionTitle, action: onAction)
                    .font(.system(size: 11.5, weight: .medium))
                    .granipaSecondaryControl()
            }
            if let onDismiss {
                IconActionButton(systemImage: "xmark", help: "Dismiss", size: 22, iconSize: 9.5, action: onDismiss)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone == .neutral ? Color.white.opacity(0.035) : tint.opacity(0.08), in: shape)
        .overlay(
            shape
                .stroke(tone == .neutral ? Theme.borderSubtle : tint.opacity(0.22), lineWidth: 1)
                .allowsHitTesting(false))
    }
}

/// Zero-shift ghost icon button; destructive variants turn red only on direct hover.
struct IconActionButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let systemImage: String
    let help: String
    var size: CGFloat = 26
    var iconSize: CGFloat = 11.5
    var destructive = false
    var isActive = false
    let action: () -> Void
    @State private var hovering = false

    private var foreground: Color {
        if destructive { return hovering ? Theme.statusListening : Theme.textTertiary }
        if isActive { return Theme.textPrimary }
        return hovering ? Theme.textPrimary : Theme.textSecondary
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(foreground)
                .frame(width: size, height: size)
                .background(
                    hovering
                        ? (destructive ? Theme.statusListening.opacity(0.12) : Theme.fillSubtle)
                        : (isActive ? Theme.fillSubtle : Color.clear),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .animation(reduceMotion ? nil : .easeOut(duration: Theme.motionFast), value: hovering)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Neutral dropdown trigger chrome (prevents macOS 26 orange `.tint` bleed).
struct DropdownMenuChip: View {
    let title: String
    var icon: String? = nil
    var active = false

    var body: some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .opacity(0.78)
            }
            Text(title)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 8.5, weight: .semibold))
                .opacity(0.6)
        }
        .toolbarControl(active: active)
    }
}

/// Clearable matte search input (inspired by zertyn-ui's clearable-input).
struct SearchFieldBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let placeholder: String
    @Binding var text: String
    var shortcut: String? = nil
    var focus: FocusState<Bool>.Binding? = nil
    var height: CGFloat = Theme.controlHeight
    @FocusState private var internalFocus: Bool

    private var isFocused: Bool { focus?.wrappedValue ?? internalFocus }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isFocused ? Theme.textSecondary : Theme.textTertiary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textPrimary)
                .focused(focus ?? $internalFocus)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
                .help("Clear search")
                .accessibilityLabel("Clear search")
            } else if let shortcut, !isFocused {
                KeycapBadge(label: shortcut)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: height)
        .background(Theme.surfaceInput, in: shape)
        .overlay(
            shape
                .stroke(isFocused ? Theme.borderFocus : Theme.border, lineWidth: 1)
                .allowsHitTesting(false))
        .animation(reduceMotion ? nil : Theme.springSwap, value: text.isEmpty)
    }
}

/// Copy button that briefly morphs into a checkmark without changing layout width
/// (inspired by zertyn-ui's button-stateful).
struct StatefulCopyButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var help = "Copy"
    var iconSize: CGFloat = 11
    var size: CGFloat = 24
    let action: () -> Void
    @State private var copied = false
    @State private var hovering = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            action()
            copied = true
            resetTask?.cancel()
            resetTask = Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: iconSize, weight: copied ? .semibold : .medium))
                .foregroundStyle(
                    copied ? Theme.statusDone : (hovering ? Theme.textPrimary : Theme.textTertiary))
                .frame(width: size, height: size)
                .background(
                    hovering ? Theme.fillSubtle : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressFadeButtonStyle())
        .animation(reduceMotion ? nil : Theme.springSwap, value: copied)
        .onHover { hovering = $0 }
        .onDisappear { resetTask?.cancel() }
        .help(copied ? "Copied" : help)
        .accessibilityLabel(copied ? "Copied" : help)
    }
}

/// Subtle sweeping shimmer label while waiting for streaming tokens or work
/// (ported from `zertyn-ui/agentes/thinking-shimmer`; static under Reduce Motion).
struct ThinkingShimmer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    var fontSize: CGFloat = 12.5
    var duration: Double = 1.65
    @State private var phase: CGFloat = -0.6

    var body: some View {
        let base = Text(text)
            .font(.system(size: fontSize, weight: .medium))
        if reduceMotion {
            base.foregroundStyle(Theme.textSecondary)
        } else {
            base
                .foregroundStyle(Theme.textTertiary)
                .overlay {
                    GeometryReader { geo in
                        let width = max(geo.size.width, 40)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .white.opacity(0.82), location: 0.5),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: width * 0.52)
                        .offset(x: phase * width)
                    }
                    .mask(base)
                    .allowsHitTesting(false)
                }
                .onAppear {
                    phase = -0.6
                    withAnimation(.linear(duration: duration).repeatForever(autoreverses: false)) {
                        phase = 1.25
                    }
                }
        }
    }
}

/// 3×3 pixel-grid wavefront loader ported 1:1 from `zertyn-ui/agentes/loading-state`.
/// Freezes smoothly to a dim static grid when Reduce Motion is enabled.
struct PixelGridLoader: View {
    enum Variant { case drive, dots, orbit }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var variant: Variant = .drive
    var cellSize: CGFloat = 4
    var gap: CGFloat = 1.5
    var color: Color = Theme.textPrimary

    private static let chevronDelays: [Double?] = (0..<9).map { i in
        let r = i / 3, c = i % 3
        return Double(c + abs(r - 1)) * 0.09
    }
    private static let orbitOrder = [0, 1, 2, 5, 8, 7, 6, 3]
    private static let orbitDelays: [Double?] = (0..<9).map { i in
        orbitOrder.firstIndex(of: i).map { Double($0) * 0.11 }
    }

    private var delays: [Double?] { variant == .orbit ? Self.orbitDelays : Self.chevronDelays }
    private var cycle: Double { variant == .orbit ? 0.95 : 0.65 }
    private var isRound: Bool { variant == .dots }

    var body: some View {
        if reduceMotion {
            grid(at: 0, frozen: true)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                grid(at: ctx.date.timeIntervalSinceReferenceDate, frozen: false)
            }
        }
    }

    private func grid(at time: TimeInterval, frozen: Bool) -> some View {
        VStack(spacing: gap) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: gap) {
                    ForEach(0..<3, id: \.self) { col in
                        let delay = delays[row * 3 + col]
                        let alpha = cellOpacity(delay: delay, time: time, frozen: frozen)
                        if isRound {
                            Circle()
                                .fill(color.opacity(alpha))
                                .frame(width: cellSize, height: cellSize)
                        } else {
                            RoundedRectangle(cornerRadius: max(0.8, cellSize * 0.25), style: .continuous)
                                .fill(color.opacity(alpha))
                                .frame(width: cellSize, height: cellSize)
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func cellOpacity(delay: Double?, time: TimeInterval, frozen: Bool) -> Double {
        guard let delay else { return 0.08 }
        if frozen { return 0.35 }
        let shifted = (time - delay).truncatingRemainder(dividingBy: cycle)
        let phase = (shifted < 0 ? shifted + cycle : shifted) / cycle
        // Exact `zt-loading-pixel-on` envelope: 0%/100% 0.15, 18%..42% 1.0, 62% 0.15.
        if phase < 0.18 {
            let t = phase / 0.18
            return 0.15 + 0.85 * (t * t * (3 - 2 * t))
        }
        if phase <= 0.42 { return 1.0 }
        if phase < 0.62 {
            let t = (phase - 0.42) / 0.20
            return 1.0 - 0.85 * (t * t * (3 - 2 * t))
        }
        return 0.15
    }
}

/// Tabular-nums mono elapsed clock (`2.4s`, `1m 08.1s`) matching `zertyn-ui/agentes/loading-state`.
struct ElapsedClockText: View {
    let since: Date
    var fontSize: CGFloat = 11

    var body: some View {
        TimelineView(.periodic(from: since, by: 0.1)) { ctx in
            Text(Self.format(max(0, ctx.date.timeIntervalSince(since))))
                .font(.system(size: fontSize, design: .monospaced).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return String(format: "%.1fs", seconds) }
        let mins = Int(seconds) / 60
        let rem = seconds - Double(mins * 60)
        return String(format: "%dm %04.1fs", mins, rem)
    }
}

/// Paired `PixelGridLoader` + shimmering label + live mono timer (`zertyn-ui/agentes/loading-state`).
struct AgentLoadingState: View {
    let label: String
    var variant: PixelGridLoader.Variant = .drive
    var since: Date? = nil
    var tint: Color = Theme.textPrimary

    var body: some View {
        HStack(spacing: 9) {
            PixelGridLoader(variant: variant, color: tint)
            ThinkingShimmer(text: label, fontSize: 13)
            if let since {
                ElapsedClockText(since: since, fontSize: 11.5)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }
}

/// High-contrast semantic status pill ported from `zertyn-ui/feedback/animated-badge`.
struct AnimatedStatusBadge: View {
    enum Status { case neutral, info, success, warning, danger, loading }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let status: Status
    let text: String
    @State private var pulse = false

    private var tint: Color {
        switch status {
        case .neutral: Theme.textSecondary
        case .info, .loading: Theme.statusProcessing
        case .success: Theme.statusDone
        case .warning: Theme.statusFailed
        case .danger: Theme.statusListening
        }
    }

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: 5.5) {
            if status == .loading {
                PixelGridLoader(variant: .dots, cellSize: 2.4, gap: 1.0, color: tint)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 5.5, height: 5.5)
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(status == .neutral ? Theme.textSecondary : tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background {
            shape.fill(
                status == .neutral
                    ? Theme.surfaceCard
                    : tint.opacity((status == .loading || status == .danger) && !reduceMotion && pulse ? 0.17 : 0.09))
        }
        .overlay(
            shape
                .stroke(status == .neutral ? Theme.border : tint.opacity(0.28), lineWidth: 1)
                .allowsHitTesting(false))
        .onAppear {
            guard !reduceMotion, status == .loading || status == .danger else { return }
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

/// Skeleton loading bars ported from `zertyn-ui/feedback/skeleton-reveal`.
struct TranscriptSkeletonView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(0..<5, id: \.self) { row in
                HStack(alignment: .top, spacing: 14) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(opacity))
                        .frame(width: 34, height: 11)
                        .padding(.top, 3)
                    VStack(alignment: .leading, spacing: 7) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.white.opacity(opacity * 1.25))
                            .frame(width: row.isMultiple(of: 2) ? 74 : 96, height: 11)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.white.opacity(opacity))
                            .frame(maxWidth: row == 1 ? 320 : .infinity)
                            .frame(height: 12)
                        if !row.isMultiple(of: 3) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.white.opacity(opacity))
                                .frame(maxWidth: row.isMultiple(of: 2) ? 460 : 280)
                                .frame(height: 12)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .accessibilityLabel("Loading transcript")
    }

    private var opacity: Double { reduceMotion ? 0.06 : (pulse ? 0.095 : 0.045) }
}

/// Shared underlined horizontal tab / filter strip with `matchedGeometryEffect` glide.
struct UnderlinedTabItem<ID: Hashable>: Identifiable {
    let id: ID
    let title: String
    var count: Int? = nil
    var showDot = false
    var dotColor: Color = Theme.accent
}

struct UnderlinedTabStrip<ID: Hashable, Trailing: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var namespace
    let items: [UnderlinedTabItem<ID>]
    let selection: ID
    var underlineColor: Color = Theme.accent
    var underlineID: String = "tab-underline"
    var spacing: CGFloat = 18
    var scrollable = false
    var showBottomHairline = true
    let onSelect: (ID) -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if scrollable {
                    ScrollView(.horizontal, showsIndicators: false) {
                        rowContent
                    }
                } else {
                    rowContent
                }
                Spacer(minLength: 0)
                trailing()
            }
            if showBottomHairline {
                Rectangle()
                    .fill(Theme.borderSubtle)
                    .frame(height: 1)
            }
        }
    }

    private var rowContent: some View {
        HStack(spacing: spacing) {
            ForEach(items) { item in
                let active = selection == item.id
                Button {
                    if reduceMotion {
                        onSelect(item.id)
                    } else {
                        withAnimation(Theme.springLayout) {
                            onSelect(item.id)
                        }
                    }
                } label: {
                    VStack(spacing: 7) {
                        HStack(spacing: 5) {
                            Text(item.title)
                                .font(.system(size: 13, weight: active ? .medium : .regular))
                                .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                            if let count = item.count, count > 0 {
                                Text("\(count)")
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            if item.showDot {
                                Circle()
                                    .fill(item.dotColor)
                                    .frame(width: 5, height: 5)
                            }
                        }
                        ZStack {
                            Color.clear.frame(height: 1.5)
                            if active {
                                Rectangle()
                                    .fill(underlineColor)
                                    .frame(height: 1.5)
                                    .matchedGeometryEffect(id: underlineID, in: namespace)
                            }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

extension UnderlinedTabStrip where Trailing == EmptyView {
    init(
        items: [UnderlinedTabItem<ID>],
        selection: ID,
        underlineColor: Color = Theme.accent,
        underlineID: String = "tab-underline",
        spacing: CGFloat = 18,
        scrollable: Bool = false,
        showBottomHairline: Bool = true,
        onSelect: @escaping (ID) -> Void
    ) {
        self.init(
            items: items,
            selection: selection,
            underlineColor: underlineColor,
            underlineID: underlineID,
            spacing: spacing,
            scrollable: scrollable,
            showBottomHairline: showBottomHairline,
            onSelect: onSelect,
            trailing: { EmptyView() })
    }
}

/// Zero-shift trailing slot swapping a resting timestamp for hover quick-actions.
struct HoverTimestampSwap<Actions: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let timestamp: String
    let hovering: Bool
    var height: CGFloat = 24
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ZStack(alignment: .trailing) {
            Text(timestamp)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .opacity(hovering ? 0 : 1)
                .allowsHitTesting(false)
            actions()
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .frame(height: height)
        .fixedSize(horizontal: true, vertical: false)
        .animation(reduceMotion ? nil : .easeOut(duration: Theme.motionFast), value: hovering)
    }
}

/// Subtle recording indicator dot with reduced-motion fallback.
struct PulsingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var color: Color = Theme.statusListening
    var size: CGFloat = 7
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .opacity(reduceMotion ? 1 : (pulse ? 0.35 : 1))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }
}

extension View {
    /// Renders custom SwiftUI `Menu` labels verbatim (fixing macOS `borderlessButton`
    /// flipping trailing chevrons to the left) without macOS 26 orange `.tint` bleed.
    func neutralBorderlessMenu(tint: Color = Theme.textPrimary) -> some View {
        self
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .tint(tint)
    }

    /// Unified frosted dark surface for HUDs, captions, and toast panels.
    func glassOverlay(cornerRadius: CGFloat = 14, opacity: Double = 0.76) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(.ultraThinMaterial, in: shape)
            .background(Theme.canvasBg.opacity(opacity), in: shape)
            .overlay(shape.stroke(Theme.overlayStroke, lineWidth: 1).allowsHitTesting(false))
    }

    /// Recessed multiline `TextEditor` container used in Settings.
    func recessedEditor(minHeight: CGFloat, maxHeight: CGFloat? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
        return self
            .lineSpacing(4)
            .foregroundStyle(Theme.textPrimary)
            .scrollContentBackground(.hidden)
            .padding(10)
            .frame(minHeight: minHeight, maxHeight: maxHeight)
            .background(Theme.surfaceInput, in: shape)
            .overlay(shape.stroke(Theme.border, lineWidth: 1).allowsHitTesting(false))
    }
}

/// Shared keyable floating `NSPanel` controller used by Clipboard & Dictation history.
private final class KeyableFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    typealias CloseHandler = (@escaping @MainActor @Sendable () -> Void) -> Void
    private let size: NSSize
    private let yOffset: CGFloat
    private let buildContent: @MainActor (AppState, @escaping CloseHandler) -> AnyView
    private var panel: KeyableFloatingPanel?
    private weak var appState: AppState?
    private var isHiding = false

    init(
        size: NSSize,
        yOffset: CGFloat,
        buildContent: @escaping @MainActor (AppState, @escaping CloseHandler) -> AnyView
    ) {
        self.size = size
        self.yOffset = yOffset
        self.buildContent = buildContent
    }

    func configure(appState: AppState) { self.appState = appState }

    func toggle() {
        if panel?.isVisible == true, !isHiding { hide() } else { show() }
    }

    func show() {
        guard let appState else { return }
        isHiding = false
        let content = buildContent(appState) { [weak self] completion in
            self?.hide(then: completion)
        }
        let host = NSHostingView(rootView: content)
        // Fixed-size panel: opt out of min/max window extrema updates so macOS 26/27
        // does not hit re-entrant `setNeedsUpdateConstraints:` during `PanelMotion`.
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        let panel: KeyableFloatingPanel
        if let existing = self.panel {
            panel = existing
            panel.contentView = host
        } else {
            panel = KeyableFloatingPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false)
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.delegate = self
            panel.contentView = host
            self.panel = panel
        }
        if let frame = NSScreen.main?.visibleFrame {
            PanelMotion.appear(
                panel,
                at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - yOffset),
                makeKey: true)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func hide(then completion: (@MainActor @Sendable () -> Void)? = nil) {
        guard let panel, panel.isVisible, !isHiding else {
            if !isHiding { panel?.contentView = nil }
            completion?()
            return
        }
        isHiding = true
        PanelMotion.disappear(panel) { [weak self, weak panel] in
            self?.isHiding = false
            panel?.contentView = nil
            completion?()
        }
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor in
            guard !self.isHiding else { return }
            self.hide()
        }
    }
}

/// Shared `.statusBar`-level borderless overlay panel host (`isHosted` tracked
/// explicitly because `NSWindow.contentView` starts as a non-nil empty `NSView`).
@MainActor
final class StatusOverlayHost {
    let size: NSSize
    let bottomMargin: CGFloat
    private(set) var panel: NSPanel?
    private(set) var isHosted = false

    init(size: NSSize, bottomMargin: CGFloat) {
        self.size = size
        self.bottomMargin = bottomMargin
    }

    func ensurePanel(ignoresMouseEvents: Bool = false, initialAlpha: CGFloat = 1) {
        guard panel == nil else { return }
        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = ignoresMouseEvents
        p.alphaValue = initialAlpha
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel = p
    }

    func show(makeRootView: () -> AnyView?) {
        guard let panel else { return }
        if !isHosted, let root = makeRootView() {
            let host = NSHostingView(rootView: root)
            // Fixed-size overlay: skip `updateWindowContentSizeExtremaIfNecessary` inside `updateConstraints`.
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: size)
            host.autoresizingMask = [.width, .height]
            panel.contentView = host
            panel.setContentSize(size)
            isHosted = true
        }
        PanelMotion.appear(panel, at: origin(for: panel))
    }

    func hide() {
        guard let panel else { return }
        if panel.isVisible {
            PanelMotion.disappear(panel) { [weak self, weak panel] in
                guard let self, let panel else { return }
                panel.contentView = nil
                self.isHosted = false
            }
        } else if isHosted {
            panel.contentView = nil
            isHosted = false
        }
    }

    private func origin(for panel: NSPanel) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return panel.frame.origin }
        return NSPoint(
            x: screen.visibleFrame.midX - panel.frame.size.width / 2,
            y: screen.visibleFrame.minY + bottomMargin)
    }
}

extension Sequence {
    /// Groups items by start-of-day, ordered newest day and newest item first.
    func groupedByDayDescending(date: (Element) -> Date, calendar: Calendar = .current) -> [(day: Date, items: [Element])] {
        Dictionary(grouping: self) { calendar.startOfDay(for: date($0)) }
            .sorted { $0.key > $1.key }
            .map { (day: $0.key, items: $0.value.sorted { date($0) > date($1) }) }
    }
}
