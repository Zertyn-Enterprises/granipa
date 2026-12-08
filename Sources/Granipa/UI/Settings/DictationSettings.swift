import Carbon.HIToolbox
import SwiftUI

struct DictationSettings: View {
    @Environment(AppState.self) private var app
    @AppStorage("dictationEngine") private var engine = "local"
    @AppStorage("meetingSystemEngine") private var meetingSystemEngine = "local"
    @AppStorage("dictationAutoPaste") private var autoPaste = true
    @AppStorage("dictationKeywords") private var keywords = ""
    @AppStorage("dictationShortcut") private var shortcut = "rightOption"
    @AppStorage("dictationLocale") private var dictationLocale = "auto"
    @AppStorage("probeLocales") private var probeLocalesRaw = "en-US,es-ES"
    @AppStorage("dictationRewrite") private var rewrite = "off"
    @AppStorage("rewriteCustomURL") private var rewriteURL = RewriteClient.defaultCustomURL
    @AppStorage("rewriteCustomModel") private var rewriteModel = RewriteClient.defaultCustomModel
    @Binding var drafts: DictationKeyDrafts

    private var probeIDs: [String] {
        LanguageDetection.parseProbeLocales(probeLocalesRaw)
    }

    var body: some View {
        SettingsScrollBody {
            SettingsGroup(
                "Activation",
                footer: "Hold to talk and release to paste, or quick-tap to toggle. Press Esc to cancel. Right ⌥ and Right ⌘ require Accessibility permission."
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Hold to dictate")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 155), spacing: 8)],
                        spacing: 8
                    ) {
                        shortcutOption(id: "rightOption", title: "Right Option", key: "⌥")
                        shortcutOption(id: "rightCommand", title: "Right Command", key: "⌘")
                        shortcutOption(id: "optionSpace", title: "Option + Space", key: "⌥ Space")
                    }
                }
                .padding(16)
                .onChange(of: shortcut) {
                    applyShortcut()
                    app.registerDictationHotkey()
                }
            }

            SettingsGroup("Recognition") {
                SettingsRow(
                    title: "Language",
                    subtitle: "Uses a single model so dictation starts immediately."
                ) {
                    Menu {
                        Button("Auto (last meeting / Mac)") { dictationLocale = "auto" }
                        if !probeIDs.isEmpty {
                            Divider()
                            ForEach(probeIDs, id: \.self) { id in
                                Button(LanguageDetection.displayName(id)) {
                                    dictationLocale = id
                                }
                            }
                        }
                    } label: {
                        SettingsMenuLabel(
                            title: dictationLocale == "auto"
                                ? "Auto" : LanguageDetection.displayName(dictationLocale))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(Theme.textPrimary)
                }

                SettingsDivider()

                SettingsRow(
                    title: "Engine",
                    subtitle: engine == "local"
                        ? "Voice stays on this Mac."
                        : "Sends your microphone audio to Meta."
                ) {
                    Menu {
                        Button("On-device (Apple)") { engine = "local" }
                        Button("Muse Voice Transcribe") { engine = "muse" }
                    } label: {
                        SettingsMenuLabel(
                            title: engine == "muse" ? "Muse cloud" : "On-device (Apple)")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(Theme.textPrimary)
                }

                if engine == "muse" || meetingSystemEngine == "muse" {
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        keyFieldRow(
                            title: "Meta API key",
                            placeholder: "Paste key",
                            text: $drafts.museKey,
                            saved: drafts.keySaved
                        ) {
                            drafts.keySaved = KeychainStore.set(
                                drafts.museKey, account: KeychainStore.museAPIKeyAccount)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Vocabulary hints")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                            SettingsInputContainer {
                                TextField("Names, products, jargon (comma-separated)", text: $keywords)
                            }
                        }
                        Text("Zero-data-retention requested · $0.18/hour.")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(16)
                }
            }

            SettingsGroup("Output") {
                SettingsToggleRow(
                    title: "Paste into front app",
                    subtitle: "Requires Accessibility. When off, text is copied to your clipboard.",
                    isOn: $autoPaste)
                .onChange(of: autoPaste) {
                    if autoPaste, !PasteService.isTrusted {
                        PasteService.requestTrust()
                    }
                }
            }

            SettingsGroup(
                "Instant rewrite",
                footer: "Only the transcribed text is sent to the rewrite endpoint — never your microphone audio."
            ) {
                SettingsRow(
                    title: "After dictation",
                    subtitle: "Cleans punctuation and obvious speech errors before pasting."
                ) {
                    Menu {
                        Button("Off") { rewrite = "off" }
                        Button("SpaceXAI (Grok)") { rewrite = "spacexai" }
                        Button("Custom (OpenAI-compatible)") { rewrite = "custom" }
                    } label: {
                        SettingsMenuLabel(title: rewriteLabel)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(Theme.textPrimary)
                }

                if rewrite == "spacexai" {
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        keyFieldRow(
                            title: "SpaceXAI API key",
                            placeholder: "xai-…",
                            text: $drafts.spaceXAIKey,
                            saved: drafts.spaceXAIKeySaved
                        ) {
                            drafts.spaceXAIKeySaved = KeychainStore.set(
                                drafts.spaceXAIKey, account: KeychainStore.spaceXAIKeyAccount)
                        }
                        Text("Uses grok-4.6 at api.x.ai (console.x.ai).")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(16)
                }

                if rewrite == "custom" {
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Base URL")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                            SettingsInputContainer {
                                TextField("http://192.168.x.x:11434/v1", text: $rewriteURL)
                                    .monospaced()
                            }
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Model")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                            SettingsInputContainer {
                                TextField("Model identifier", text: $rewriteModel)
                                    .monospaced()
                            }
                        }
                        keyFieldRow(
                            title: "API key (optional)",
                            placeholder: "Bearer token",
                            text: $drafts.customKey,
                            saved: drafts.customKeySaved
                        ) {
                            drafts.customKeySaved = KeychainStore.set(
                                drafts.customKey, account: KeychainStore.rewriteCustomKeyAccount)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .onAppear {
            drafts.loadOnce { KeychainStore.get(account: $0) }
        }
    }

    private var rewriteLabel: String {
        switch rewrite {
        case "spacexai": "SpaceXAI (Grok)"
        case "custom": "Custom endpoint"
        default: "Off"
        }
    }

    private func shortcutOption(id: String, title: String, key: String) -> some View {
        let active = shortcut == id
        return Button {
            shortcut = id
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12.5, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(key)
                    .font(.system(size: 11, weight: .medium).monospaced())
                    .foregroundStyle(active ? Theme.textPrimary : Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                active ? Color.white.opacity(0.09) : Theme.surfaceInput,
                in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                    .stroke(active ? Theme.borderFocus : Theme.borderSubtle, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func keyFieldRow(
        title: String,
        placeholder: String,
        text: Binding<String>,
        saved: Bool?,
        onSave: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                if saved == true {
                    Text("Saved in Keychain")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.statusDone)
                } else if saved == false {
                    Text("Couldn't save in Keychain")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.statusFailed)
                }
            }
            HStack(spacing: 8) {
                SettingsInputContainer {
                    SecureField(placeholder, text: text)
                }
                Button("Save", action: onSave)
                    .font(.system(size: 12, weight: .medium))
                    .granipaSecondaryControl()
            }
        }
    }

    private func applyShortcut() {
        switch shortcut {
        case "rightCommand":
            UserDefaults.standard.set(Int(kVK_RightCommand), forKey: "dictationKeyCode")
            UserDefaults.standard.set(0, forKey: "dictationModifiers")
        case "optionSpace":
            UserDefaults.standard.set(Int(kVK_Space), forKey: "dictationKeyCode")
            UserDefaults.standard.set(Int(optionKey), forKey: "dictationModifiers")
        default:
            UserDefaults.standard.set(Int(kVK_RightOption), forKey: "dictationKeyCode")
            UserDefaults.standard.set(0, forKey: "dictationModifiers")
        }
    }
}
