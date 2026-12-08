import ServiceManagement
import Speech
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppState.self) private var app
    @AppStorage("defaultLocale") private var defaultLocale = "auto"
    @AppStorage("liveMeetingASR") private var liveMeetingASR = false
    @AppStorage("meetingCaptionsEnabled") private var meetingCaptions = true
    @AppStorage("meetingSystemEngine") private var meetingSystemEngine = "local"
    @AppStorage("meetingDetectionEnabled") private var meetingDetection = true
    @AppStorage("autoStopMode") private var autoStopMode = "ask"
    @AppStorage("audioRetentionDays") private var audioRetentionDays = 0
    @AppStorage("probeLocales") private var probeLocalesRaw = "en-US,es-ES"
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var supportedLocales: [Locale] = []
    @State private var notificationsDenied = false

    private var probeSelection: [String] {
        probeLocalesRaw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        SettingsScrollBody {
            SettingsGroup(
                "Language",
                footer: defaultLocale == "auto"
                    ? "Grañipa probes both microphone and computer audio to pick the right language. Each model downloads once on device."
                    : nil
            ) {
                SettingsRow(
                    title: "Meeting language",
                    subtitle: "Used when starting a new recording."
                ) {
                    Menu {
                        Button("Auto-detect") { defaultLocale = "auto" }
                        if !supportedLocales.isEmpty {
                            Divider()
                            ForEach(supportedLocales, id: \.identifier) { locale in
                                let id = locale.identifier(.bcp47)
                                Button(LanguageDetection.displayName(id)) {
                                    defaultLocale = id
                                }
                            }
                        }
                    } label: {
                        SettingsMenuLabel(
                            title: defaultLocale == "auto"
                                ? "Auto-detect" : LanguageDetection.displayName(defaultLocale))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(Theme.textPrimary)
                }

                if defaultLocale == "auto" {
                    let selectedProbes = probeSelection
                    let atLimit = selectedProbes.count >= LanguageDetection.maxProbeLocales
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Languages to detect")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Text("\(selectedProbes.count) of \(LanguageDetection.maxProbeLocales)")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(Theme.textTertiary)
                        }
                        if supportedLocales.isEmpty {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("Loading available languages…")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            .padding(.vertical, 4)
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 116), spacing: 6)],
                                alignment: .leading,
                                spacing: 6
                            ) {
                                ForEach(supportedLocales, id: \.identifier) { locale in
                                    let id = locale.identifier(.bcp47)
                                    let included = LanguageDetection.probeIncludesLanguage(
                                        selectedProbes, of: id)
                                    let canDisable = selectedProbes.count > 1
                                    let disabled = (!included && atLimit) || (included && !canDisable)
                                    Button {
                                        let next = LanguageDetection.toggleProbeLanguage(
                                            selectedProbes, localeID: id, enabled: !included)
                                        if !next.isEmpty {
                                            probeLocalesRaw = next.joined(separator: ",")
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            if included {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(Theme.accent)
                                            }
                                            Text(LanguageDetection.displayName(id))
                                                .font(.system(size: 12, weight: included ? .medium : .regular))
                                                .foregroundStyle(
                                                    included ? Theme.textPrimary : Theme.textSecondary)
                                                .lineLimit(1)
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 6)
                                        .background(
                                            included
                                                ? Color.white.opacity(0.09)
                                                : Theme.surfaceInput,
                                            in: RoundedRectangle(
                                                cornerRadius: 7, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .stroke(
                                                    included ? Theme.borderHover : Theme.borderSubtle,
                                                    lineWidth: 1))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(disabled)
                                    .opacity(!included && atLimit ? 0.38 : 1)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }

            SettingsGroup("Transcription") {
                SettingsToggleRow(
                    title: "Live transcription",
                    subtitle: "Streams speech during recording. Off by default to keep CPU low; meetings transcribe right after you stop.",
                    isOn: $liveMeetingASR)
                .onChange(of: liveMeetingASR) { syncLiveCaptionsOverlay() }

                SettingsDivider()

                SettingsToggleRow(
                    title: "Live captions overlay",
                    subtitle: liveMeetingASR
                        ? "Floating captions while recording. Stays on this Mac."
                        : "Requires live transcription.",
                    isOn: $meetingCaptions,
                    disabled: !liveMeetingASR)
                .onChange(of: meetingCaptions) { syncLiveCaptionsOverlay() }

                SettingsDivider()

                SettingsRow(
                    title: "Remote audio engine",
                    subtitle: computerAudioHelp,
                    disabled: !liveMeetingASR
                ) {
                    Menu {
                        Button("On-device (Apple)") { meetingSystemEngine = "local" }
                        Button("Muse (remote audio only)") { meetingSystemEngine = "muse" }
                    } label: {
                        SettingsMenuLabel(
                            title: meetingSystemEngine == "muse"
                                ? "Muse (cloud)" : "On-device (Apple)")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(Theme.textPrimary)
                    .disabled(!liveMeetingASR)
                }

                if meetingSystemEngine == "muse", !KeychainStore.hasMuseKey() {
                    SettingsNotice(
                        text: "No Muse API key saved. Remote audio stays on this Mac until you add one in Settings → Dictation."
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }

            SettingsGroup("Meeting detection") {
                SettingsToggleRow(
                    title: "Detect calls automatically",
                    subtitle: "Watches for meeting apps using your microphone.",
                    isOn: $meetingDetection)
                .onChange(of: meetingDetection) {
                    meetingDetection ? app.detector.start() : app.detector.stop()
                }

                if meetingDetection, notificationsDenied {
                    SettingsNotice(
                        icon: "bell.slash",
                        text: "Notifications are off, so detection only shows an in-app banner. Enable them in System Settings → Notifications → Grañipa."
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }

                SettingsDivider()

                SettingsRow(
                    title: "When call ends",
                    subtitle: meetingDetection
                        ? "Action once the meeting app releases the microphone."
                        : "Requires automatic call detection.",
                    disabled: !meetingDetection
                ) {
                    Menu {
                        Button("Do nothing") { autoStopMode = "off" }
                        Button("Ask to stop") { autoStopMode = "ask" }
                        Button("Stop automatically") { autoStopMode = "auto" }
                    } label: {
                        SettingsMenuLabel(title: autoStopLabel)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(Theme.textPrimary)
                    .disabled(!meetingDetection)
                }
            }

            SettingsGroup("Storage & startup") {
                SettingsRow(
                    title: "Keep audio files",
                    subtitle: "Transcripts and notes stay forever. Only deletes m4a recordings (~30 MB/hr)."
                ) {
                    Menu {
                        Button("Forever") { audioRetentionDays = 0 }
                        Button("7 days") { audioRetentionDays = 7 }
                        Button("30 days") { audioRetentionDays = 30 }
                        Button("90 days") { audioRetentionDays = 90 }
                    } label: {
                        SettingsMenuLabel(title: retentionLabel)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(Theme.textPrimary)
                }

                SettingsDivider()

                SettingsToggleRow(
                    title: "Launch at login",
                    subtitle: "Start Grañipa automatically when you sign in to macOS.",
                    isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) {
                    do {
                        if launchAtLogin {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                    } catch {
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            }
        }
        .task {
            notificationsDenied = await NotificationManager.authorizationDenied()
            let locales = await SpeechTranscriber.supportedLocales
            supportedLocales = dedupeByLanguage(locales).sorted {
                LanguageDetection.displayName($0.identifier(.bcp47))
                    < LanguageDetection.displayName($1.identifier(.bcp47))
            }
        }
    }

    private var autoStopLabel: String {
        switch autoStopMode {
        case "off": "Do nothing"
        case "auto": "Stop automatically"
        default: "Ask to stop"
        }
    }

    private var retentionLabel: String {
        switch audioRetentionDays {
        case 7: "7 days"
        case 30: "30 days"
        case 90: "90 days"
        default: "Forever"
        }
    }

    private var computerAudioHelp: String {
        if !liveMeetingASR {
            return "Applies only during live transcription. After Stop, both channels run on device."
        }
        return meetingSystemEngine == "muse"
            ? "Sends remote participants' audio to Meta. Your mic always stays on this Mac."
            : "Both channels transcribe locally on this Mac."
    }

    private func syncLiveCaptionsOverlay() {
        CaptionsOverlayController.shared.setVisible(app.recorder.isRecording)
    }

    private func dedupeByLanguage(_ locales: [Locale]) -> [Locale] {
        let preferredRegion: [String: String] = [
            "en": "US", "es": "ES", "zh": "CN", "yue": "CN", "pt": "BR",
            "fr": "FR", "de": "DE", "it": "IT", "ja": "JP", "ko": "KR", "ar": "SA",
        ]
        var byLanguage: [String: [Locale]] = [:]
        for locale in locales {
            let code = locale.language.languageCode?.identifier ?? locale.identifier
            byLanguage[code, default: []].append(locale)
        }
        let currentRegion = Locale.current.region?.identifier
        return byLanguage.map { code, variants in
            if let match = variants.first(where: { $0.region?.identifier == currentRegion }) {
                return match
            }
            if let preferred = preferredRegion[code],
                let match = variants.first(where: { $0.region?.identifier == preferred })
            {
                return match
            }
            return variants.sorted { $0.identifier < $1.identifier }[0]
        }
    }
}
