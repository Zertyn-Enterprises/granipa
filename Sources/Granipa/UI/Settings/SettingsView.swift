import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general, dictation, shortcuts, permissions, ai, extras, integrations

    var id: String { rawValue }

    /// Single source for the pane Settings opens on.
    static let initialSelection = SettingsSection.general

    var title: String {
        switch self {
        case .general: "General"
        case .dictation: "Dictation"
        case .shortcuts: "Shortcuts"
        case .permissions: "Permissions"
        case .ai: "AI"
        case .extras: "Extras"
        case .integrations: "Integrations"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .dictation: "mic"
        case .shortcuts: "keyboard"
        case .permissions: "lock.shield"
        case .ai: "wand.and.stars"
        case .extras: "puzzlepiece"
        case .integrations: "network"
        }
    }

    var caption: String {
        switch self {
        case .general: "Meeting language, detection, recording"
        case .dictation: "Hold-to-talk, engine and rewrite"
        case .shortcuts: "Hotkeys and window actions"
        case .permissions: "Access and system permissions"
        case .ai: "Providers and note templates"
        case .extras: "Clipboard and window snapping"
        case .integrations: "Local API and webhooks"
        }
    }

    var subPages: [SettingsSubPage] {
        switch self {
        case .ai: [.providers, .templates]
        case .extras: [.clipboardAndOCR, .windows]
        case .integrations: [.api, .webhooks]
        case .general, .dictation, .shortcuts, .permissions: []
        }
    }
}

enum SettingsSubPage: String, Hashable, Identifiable {
    case providers, templates
    case clipboardAndOCR, windows
    case api, webhooks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .providers: "Providers"
        case .templates: "Templates"
        case .clipboardAndOCR: "Clipboard & OCR"
        case .windows: "Windows"
        case .api: "API"
        case .webhooks: "Webhooks"
        }
    }
}

enum SettingsLayout {
    /// Pinned by SettingsShellTests.
    static let contentMaxWidth: CGFloat = 760
}

struct SettingsSession {
    var section = SettingsSection.initialSelection
    var aiPane = SettingsSubPage.providers
    var extrasPane = SettingsSubPage.clipboardAndOCR
    var integrationsPane = SettingsSubPage.api
    var dictationKeyDrafts = DictationKeyDrafts()
    var webhookDrafts = EditorDrafts<Webhook>()
    var templateDrafts = EditorDrafts<MeetingTemplate>()
}

struct DictationKeyDrafts {
    var museKey = ""
    var keySaved: Bool?
    var spaceXAIKey = ""
    var spaceXAIKeySaved: Bool?
    var customKey = ""
    var customKeySaved: Bool?
    private var loadedFromKeychain = false

    mutating func loadOnce(_ read: (String) -> String?) {
        guard !loadedFromKeychain else { return }
        museKey = read(KeychainStore.museAPIKeyAccount) ?? ""
        spaceXAIKey = read(KeychainStore.spaceXAIKeyAccount) ?? ""
        customKey = read(KeychainStore.rewriteCustomKeyAccount) ?? ""
        loadedFromKeychain = true
    }
}

struct EditorDrafts<Item: Identifiable> {
    private var drafts: [Item.ID: Item] = [:]

    subscript(item: Item) -> Item {
        get { drafts[item.id] ?? item }
        set { drafts[item.id] = newValue }
    }

    mutating func remove(id: Item.ID) {
        drafts.removeValue(forKey: id)
    }
}

@MainActor
@Observable
final class SettingsSessionStore {
    var section = SettingsSection.initialSelection
    var aiPane = SettingsSubPage.providers
    var extrasPane = SettingsSubPage.clipboardAndOCR
    var integrationsPane = SettingsSubPage.api
    var dictationKeyDrafts = DictationKeyDrafts()
    var webhookDrafts = EditorDrafts<Webhook>()
    var templateDrafts = EditorDrafts<MeetingTemplate>()
}

struct SettingsView: View {
    @Bindable var session: SettingsSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        page
            .animation(
                reduceMotion ? nil : .easeOut(duration: Theme.motionFast),
                value: session.section)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvasBg)
    }

    @ViewBuilder
    private var page: some View {
        switch session.section {
        case .general:
            SettingsPage(
                title: "General",
                subtitle: "Language, transcription, call detection, and storage."
            ) {
                GeneralSettings()
            }
        case .dictation:
            SettingsPage(
                title: "Dictation",
                subtitle: "Hold-to-talk shortcut, recognition engine, and cleanup."
            ) {
                DictationSettings(drafts: $session.dictationKeyDrafts)
            }
        case .shortcuts:
            SettingsPage(
                title: "Shortcuts",
                subtitle: "Macro key and global bindings for tools and windows."
            ) {
                ShortcutsSettings()
            }
        case .permissions:
            PermissionsSettings()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Theme.canvasBg)
                .transition(.opacity)
        case .ai:
            SettingsPage(
                title: "AI",
                subtitle: "CLI notes providers, speaker labels, and templates."
            ) {
                SettingsSubNav(pages: SettingsSection.ai.subPages, selection: $session.aiPane)
                if session.aiPane == .templates {
                    TemplateSettings(drafts: $session.templateDrafts)
                } else {
                    AISettings()
                }
            }
        case .extras:
            SettingsPage(
                title: "Extras",
                subtitle: "Clipboard history, OCR, and window snapping."
            ) {
                SettingsSubNav(
                    pages: SettingsSection.extras.subPages,
                    selection: $session.extrasPane)
                if session.extrasPane == .windows {
                    WindowSettings()
                } else {
                    ProductivitySettings()
                }
            }
        case .integrations:
            SettingsPage(
                title: "Integrations",
                subtitle: "Local REST API and outgoing webhooks."
            ) {
                SettingsSubNav(
                    pages: SettingsSection.integrations.subPages,
                    selection: $session.integrationsPane)
                if session.integrationsPane == .webhooks {
                    WebhookSettings(drafts: $session.webhookDrafts)
                } else {
                    APISettings()
                }
            }
        }
    }
}

struct SettingsSidebar: View {
    let selection: SettingsSection
    let isRecording: Bool
    let select: (SettingsSection) -> Void
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Color.clear.frame(height: 32)

            Button(action: onBack) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Back")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(Theme.textSecondary)
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHighlight(cornerRadius: Theme.radiusS)
            .help("Back to app")
            .accessibilityLabel("Back to app")
            .padding(.bottom, 10)

            Text("Settings")
                .font(.system(size: 14.5, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 9)
                .padding(.bottom, 10)
                .accessibilityAddTraits(.isHeader)

            ForEach(SettingsSection.allCases) { section in
                SettingsNavItem(
                    title: section.title,
                    icon: section.icon,
                    isActive: selection == section
                ) {
                    select(section)
                }
                .accessibilityLabel(section.title)
            }

            Spacer(minLength: 12)

            if isRecording {
                HStack(spacing: 7) {
                    Circle().fill(Theme.statusListening).frame(width: 6, height: 6)
                    Text("Recording")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 6)
            }

            Text(versionLabel)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .padding(.leading, 9)
                .padding(.bottom, 6)
        }
        .padding(.horizontal, 11)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.sidebarBg)
    }

    private var versionLabel: String {
        let version =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return version.map { "Grañipa \($0)" } ?? "Grañipa"
    }
}

private struct SettingsNavItem: View {
    let title: String
    let icon: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: isActive ? .medium : .regular))
                    .foregroundStyle(isActive ? Theme.textPrimary : Theme.textSecondary)
                    .frame(width: 20, height: 18)
                Text(title)
                    .font(.system(size: 13, weight: isActive ? .medium : .regular))
                    .foregroundStyle(isActive ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6.5)
            .padding(.horizontal, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .background {
            if isActive {
                RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            }
        }
        .hoverHighlight(cornerRadius: Theme.radiusS)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

struct SettingsPage<Content: View>: View {
    let title: String
    let subtitle: String
    private let content: Content

    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Theme.pageTitleFont)
                    .tracking(-0.4)
                    .foregroundStyle(Theme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 28)
        .padding(.top, 26)
        .padding(.bottom, 12)
        .frame(maxWidth: SettingsLayout.contentMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.canvasBg)
        .transition(.opacity)
    }
}

private struct SettingsSubNav: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var navNamespace
    let pages: [SettingsSubPage]
    @Binding var selection: SettingsSubPage

    var body: some View {
        HStack(spacing: 18) {
            ForEach(pages) { page in
                let active = selection == page
                Button {
                    if reduceMotion {
                        selection = page
                    } else {
                        withAnimation(.easeOut(duration: Theme.motionFast)) {
                            selection = page
                        }
                    }
                } label: {
                    VStack(spacing: 7) {
                        Text(page.title)
                            .font(.system(size: 13, weight: active ? .medium : .regular))
                            .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                        ZStack {
                            Color.clear.frame(height: 1.5)
                            if active {
                                Rectangle()
                                    .fill(Theme.accent)
                                    .frame(height: 1.5)
                                    .matchedGeometryEffect(id: "settings-sub", in: navNamespace)
                            }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderSubtle).frame(height: 1)
        }
    }
}

// MARK: - Shared responsive Settings primitives

struct SettingsScrollBody<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                content()
            }
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
    }
}

struct SettingsGroup<HeaderAccessory: View, Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var accessory: () -> HeaderAccessory
    @ViewBuilder var content: () -> Content

    init(
        _ title: String,
        footer: String? = nil,
        @ViewBuilder accessory: @escaping () -> HeaderAccessory,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 8)
                accessory()
            }
            .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(cornerRadius: Theme.radiusM)

            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 11.5))
                    .lineSpacing(2)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
    }
}

extension SettingsGroup where HeaderAccessory == EmptyView {
    init(
        _ title: String,
        footer: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title, footer: footer, accessory: { EmptyView() }, content: content)
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.borderSubtle)
            .frame(height: 1)
            .padding(.horizontal, 16)
    }
}

/// Responsive row: places `trailing` beside labels when room allows, and wraps
/// neatly underneath on narrow windows so controls never clip.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var disabled = false
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                labelStack
                    .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
                trailing()
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 10) {
                labelStack
                trailing()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(disabled ? 0.5 : 1)
    }

    private var labelStack: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .lineSpacing(2)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .lineSpacing(2)
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(disabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .opacity(disabled ? 0.5 : 1)
    }
}

struct SettingsMenuLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 8.5, weight: .semibold))
                .opacity(0.6)
        }
        .toolbarControl()
    }
}

struct SettingsNotice: View {
    enum Tone { case neutral, warning, success }
    var tone: Tone = .warning
    var icon: String = "exclamationmark.triangle"
    let text: String

    private var tint: Color {
        switch tone {
        case .neutral: Theme.textSecondary
        case .warning: Theme.statusFailed
        case .success: Theme.statusDone
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint)
                .padding(.top, 1.5)
            Text(text)
                .font(.system(size: 11.5))
                .lineSpacing(2)
                .foregroundStyle(tone == .neutral ? Theme.textSecondary : tint.opacity(0.95))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tone == .neutral ? Color.white.opacity(0.03) : tint.opacity(0.08),
            in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                .stroke(
                    tone == .neutral ? Theme.borderSubtle : tint.opacity(0.22),
                    lineWidth: 1))
    }
}

struct SettingsInputContainer<Content: View>: View {
    var focused = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10)
            .frame(minHeight: Theme.controlHeight)
            .background(
                Theme.surfaceInput,
                in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                    .stroke(focused ? Theme.borderFocus : Theme.border, lineWidth: 1))
    }
}
