import ServiceManagement
import Speech
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppState.self) private var app
    @AppStorage("meetingOrganizer") private var organizer = OrganizerMode.automatic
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
    @State private var storageSummary: AudioStorageSummary?
    @State private var pendingPurgeDays: Int?
    @State private var showPurgeConfirm = false
    @State private var isPurgingAudio = false

    private var probeSelection: [String] {
        probeLocalesRaw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func languageChip(_ id: String) -> some View {
        HStack(spacing: 5) {
            Text(LanguageDetection.displayName(id))
            if probeSelection.count > 1 {
                Button { setLanguage(id, enabled: false) } label: {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Stop detecting \(LanguageDetection.displayName(id))")
                .accessibilityLabel("Remove \(LanguageDetection.displayName(id))")
            }
        }
        .toolbarControl(active: true)
    }

    private var addLanguageMenu: some View {
        Menu {
            ForEach(supportedLocales, id: \.identifier) { locale in
                let id = locale.identifier(.bcp47)
                if !LanguageDetection.probeIncludesLanguage(probeSelection, of: id) {
                    Button(LanguageDetection.displayName(id)) { setLanguage(id, enabled: true) }
                }
            }
        } label: {
            Label("Add", systemImage: "plus").toolbarControl()
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .disabled(supportedLocales.isEmpty)
        .accessibilityLabel("Add language")
    }

    private func setLanguage(_ id: String, enabled: Bool) {
        let next = LanguageDetection.toggleProbeLanguage(probeSelection, localeID: id, enabled: enabled)
        if !next.isEmpty { probeLocalesRaw = next.joined(separator: ",") }
    }

    var body: some View {
        SettingsScrollBody {
            SettingsGroup(
                "Language",
                footer: defaultLocale == "auto"
                    ? "Each language downloads once and stays on this Mac."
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
                    .neutralBorderlessMenu()
                }

                if defaultLocale == "auto" {
                    SettingsDivider()
                    SettingsRow(title: "Languages to detect", subtitle: "Up to \(LanguageDetection.maxProbeLocales). Fewer is more accurate.") {
                        HStack(spacing: 6) {
                            ForEach(probeSelection, id: \.self) { id in languageChip(id) }
                            if probeSelection.count < LanguageDetection.maxProbeLocales { addLanguageMenu }
                        }
                    }
                }
            }

            SettingsGroup("Transcription") {
                SettingsToggleRow(
                    title: "Live transcription",
                    subtitle: "Shows the text while you record, and uses more battery. When off, the text comes right after you stop.",
                    isOn: $liveMeetingASR)
                .onChange(of: liveMeetingASR) { syncLiveCaptionsOverlay() }

                if liveMeetingASR {
                    SettingsDivider()

                    SettingsToggleRow(
                        title: "Live captions overlay",
                        subtitle: "Floating captions while recording. Stays on this Mac.",
                        isOn: $meetingCaptions)
                    .onChange(of: meetingCaptions) { syncLiveCaptionsOverlay() }

                    SettingsDivider()

                    SettingsRow(
                        title: "Remote audio engine",
                        subtitle: computerAudioHelp
                    ) {
                        Menu {
                            Button("On-device (Apple)") { meetingSystemEngine = "local" }
                            Button("Muse (remote audio only)") { meetingSystemEngine = "muse" }
                        } label: {
                            SettingsMenuLabel(
                                title: meetingSystemEngine == "muse"
                                    ? "Muse (cloud)" : "On-device (Apple)")
                        }
                        .neutralBorderlessMenu()
                    }

                    if meetingSystemEngine == "muse", !KeychainStore.hasMuseKey() {
                        SettingsNotice(
                            text: "No Muse API key saved. Remote audio stays on this Mac until you add one in Settings → Dictation."
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                }
            }

            SettingsGroup("Meeting organizer", footer: "Works on this Mac. A task is never marked done without asking you.") {
                SettingsRow(title: "After recording", subtitle: "Files each meeting in its project and finds follow-ups.") {
                    Menu {
                        Picker("After recording", selection: $organizer) {
                            ForEach(OrganizerMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        SettingsMenuLabel(title: organizer.rawValue)
                    }
                    .neutralBorderlessMenu()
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
                        ? "What to do when the meeting app stops using the microphone."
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
                    .neutralBorderlessMenu()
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
                    .neutralBorderlessMenu()
                }

                SettingsDivider()

                SettingsRow(
                    title: "Saved audio on disk",
                    subtitle: storageSummary?.descriptionText ?? "Calculating…"
                ) {
                    Menu {
                        Button("Older than 30 days") {
                            pendingPurgeDays = 30
                            showPurgeConfirm = true
                        }
                        Button("Older than 90 days") {
                            pendingPurgeDays = 90
                            showPurgeConfirm = true
                        }
                        Divider()
                        Button("All saved audio", role: .destructive) {
                            pendingPurgeDays = nil
                            showPurgeConfirm = true
                        }
                    } label: {
                        SettingsMenuLabel(title: isPurgingAudio ? "Cleaning…" : "Free space")
                    }
                    .neutralBorderlessMenu()
                    .disabled(isPurgingAudio || (storageSummary?.fileCount ?? 0) == 0)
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
            async let storageTask = inspectAudioStorage()
            let locales = await SpeechTranscriber.supportedLocales
            supportedLocales = dedupeByLanguage(locales).sorted {
                LanguageDetection.displayName($0.identifier(.bcp47))
                    < LanguageDetection.displayName($1.identifier(.bcp47))
            }
            storageSummary = await storageTask
        }
        .confirmationDialog(
            purgeDialogTitle,
            isPresented: $showPurgeConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete audio files", role: .destructive) {
                let days = pendingPurgeDays
                isPurgingAudio = true
                Task {
                    let result = await app.purgeSavedAudio(olderThanDays: days)
                    storageSummary = await inspectAudioStorage()
                    isPurgingAudio = false
                    if result.count == 0 {
                        ToastController.shared.show("No matching audio files to remove")
                    } else {
                        let freed = AudioStorage.formatBytes(result.freedBytes)
                        let label = result.count == 1 ? "1 recording" : "\(result.count) recordings"
                        ToastController.shared.show("Freed \(freed) from \(label)")
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Transcripts, AI notes, and action items stay untouched. Only .m4a audio files are deleted.")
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

    private var purgeDialogTitle: String {
        if let days = pendingPurgeDays {
            return "Delete audio older than \(days) days?"
        }
        return "Delete all saved audio?"
    }

    private func inspectAudioStorage() async -> AudioStorageSummary {
        await Task.detached(priority: .utility) {
            guard let root = try? AppPaths.audioRootURL() else { return .empty }
            return AudioStorage.inspect(rootDirectory: root)
        }.value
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
