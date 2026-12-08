import SwiftUI

enum OnboardingDefaults {
    /// The notes provider to preselect: the first installed CLI, unless the
    /// user already picked one.
    static func provider(installedIDs: [String], chosen: String?) -> String? {
        chosen == nil ? installedIDs.first : nil
    }
}

struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("onboardingCompleted") private var onboardingCompleted = false
    @AppStorage("windowSnappingEnabled") private var windowSnapping = true
    @State private var step = 0
    @State private var installedProviderIDs: [String] = []
    @State private var checkedProviders = false

    private let totalSteps = 3

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: permissions
                default: toolsAndShortcuts
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 28)
            .padding(.top, 36)
            .padding(.bottom, 20)

            footer
        }
        .frame(width: 540, height: 590)
        .background(Theme.canvasBg)
        .preferredColorScheme(.dark)
    }

    // MARK: - Step 0

    private var welcome: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 76, height: 76)
            Text("Welcome to Grañipa")
                .font(.system(size: 26, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(Theme.textPrimary)
            VStack(spacing: 10) {
                bullet("waveform", "Records meetings without a bot — your mic and the other participants, straight from system audio.")
                bullet("cpu", "Records on this Mac and transcribes after you stop. Live transcription is off until you turn it on in Settings. Audio never leaves unless you opt into a cloud engine.")
                bullet("mic", "Hold \(DictationController.shortcutLabel) to dictate into any app — same feel as Superwhisper.")
                bullet("wand.and.stars", "Turns your rough notes into polished reports using the AI CLI you already pay for.")
                bullet("lock", "Local by default: no accounts, no telemetry. Cloud engines are off until you turn them on.")
            }
            .padding(.top, 6)
            Spacer()
        }
    }

    // MARK: - Step 1

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Permissions, explained")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(Theme.textPrimary)
            Text("Calendars and Notifications are requested when Grañipa first opens, and Accessibility too while the dictation key is Right Option or Right Command. macOS asks for the rest the first time you use the feature that needs it. This list shows the live status (revisit it anytime in Settings → Permissions):")
                .font(Theme.fontBody)
                .foregroundStyle(Theme.textSecondary)

            PermissionsListView()
            Spacer()
        }
    }

    // MARK: - Step 2

    private var toolsAndShortcuts: some View {
        let installedSet = Set(installedProviderIDs)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Your AI & shortcuts")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(Theme.textPrimary)

            Text("AI providers detected (used for note enhancement — install and log into at least one):")
                .font(Theme.fontBody)
                .foregroundStyle(Theme.textSecondary)
            VStack(spacing: 6) {
                ForEach(LLMProviders.all) { spec in
                    let installed = installedSet.contains(spec.id)
                    HStack {
                        Image(systemName: installed ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(installed ? Theme.statusDone : Theme.textTertiary)
                        Text(spec.displayName)
                            .font(Theme.fontBody)
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        if installed {
                            Text("Installed")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.statusDone)
                        }
                    }
                }
            }
            .padding(14)
            .card(cornerRadius: Theme.radiusL)

            if checkedProviders, installedSet.isEmpty, let claude = LLMProviders.spec(id: "claude"),
                let install = claude.installCommand
            {
                HStack(spacing: 6) {
                    Text("None yet? Paste in Terminal:")
                        .font(Theme.fontCaption)
                        .foregroundStyle(Theme.textSecondary)
                    Text(install)
                        .font(Theme.fontSmall.monospaced())
                        .foregroundStyle(Theme.textPrimary)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(install, forType: .string)
                        ToastController.shared.show("Copied")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(Theme.fontSmall)
                    }
                    .buttonStyle(.plain)
                }
                Text("Then: \(claude.loginHint)")
                    .font(Theme.fontSmall)
                    .foregroundStyle(Theme.textTertiary)
            }

            Text("Shortcuts that work everywhere:")
                .font(Theme.fontBody)
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 4)
            VStack(spacing: 6) {
                shortcutRow("\(DictationController.shortcutLabel) hold", "Dictate into the front app")
                shortcutRow("During a call", "Live captions if live transcription is on (Settings → General)")
                ForEach(ExtraShortcut.allCases) { item in
                    shortcutRow(WindowShortcuts.chordLabel(for: item), item.title)
                }
                if windowSnapping {
                    shortcutRow(
                        [WindowAction.leftHalf, .rightHalf, .maximize]
                            .map { WindowShortcuts.chordLabel(for: $0) }
                            .joined(separator: " "),
                        "Snap & maximize windows")
                }
            }
            .padding(14)
            .card(cornerRadius: Theme.radiusL)
            Text("Cloud engines (Muse transcription, instant rewrite) stay off until you enable them in Settings → Dictation.")
                .font(Theme.fontSmall)
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 2)
            Spacer()
        }
        .task {
            let found = await Task.detached(priority: .utility) {
                LLMProviders.all.compactMap { spec in
                    LLMProviders.resolveExecutable(named: spec.executableName) == nil ? nil : spec.id
                }
            }.value
            guard !Task.isCancelled else { return }
            installedProviderIDs = found
            checkedProviders = true
            if let id = OnboardingDefaults.provider(
                installedIDs: found,
                chosen: UserDefaults.standard.string(forKey: "llmProvider"))
            {
                UserDefaults.standard.set(id, forKey: "llmProvider")
            }
        }
    }

    // MARK: - Pieces

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 22, height: 22)
                .padding(.top, 1)
            Text(text)
                .font(Theme.fontBody)
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
    }

    private func shortcutRow(_ keys: String, _ what: String) -> some View {
        HStack {
            Text(keys)
                .font(Theme.fontCaption.weight(.semibold).monospaced())
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Theme.fillSubtle, in: RoundedRectangle(cornerRadius: 5))
            Text(what)
                .font(Theme.fontBody)
                .foregroundStyle(Theme.textSecondary)
            Spacer()
        }
    }

    private var footer: some View {
        HStack {
            if step > 0 {
                Button("Back") { step -= 1 }
                    .font(.system(size: 13, weight: .medium))
                    .granipaSecondaryControl()
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(0..<totalSteps, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? Theme.accent : (index < step ? Theme.accent.opacity(0.45) : Theme.strokeStrong))
                        .frame(width: index == step ? 24 : 8, height: 5)
                }
            }
            Spacer()
            Button(step == totalSteps - 1 ? "Get started" : "Continue") {
                if step == totalSteps - 1 {
                    onboardingCompleted = true
                    dismiss()
                } else {
                    step += 1
                }
            }
            .granipaPrimaryControl()
            .keyboardShortcut(.defaultAction)
        }
        .padding(20)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }
}
