import SwiftUI

struct AISettings: View {
    @Environment(AppState.self) private var app
    @AppStorage("llmProvider") private var llmProvider = "claude"
    @AppStorage(AskPreferences.manualControlsKey) private var askManualControls = false
    @AppStorage("diarizationEnabled") private var diarizationEnabled = true
    @AppStorage("inferSpeakerNames") private var inferSpeakerNames = true
    @AppStorage(Glossary.defaultsKey) private var glossaryRaw = ""
    @State private var resolvedPaths: [String: String] = [:]
    @State private var discoveredModels: [String] = []
    @State private var defaultModelDraft = ""
    @State private var defaultEffort: LLMReasoningEffort = .auto
    @State private var defaultSpeedTier: LLMSpeedTier = .auto
    @State private var voiceprints: [SpeakerVoiceprint] = []
    @State private var refreshTick = 0

    var body: some View {
        let termCount = Glossary.parse(glossaryRaw).count
        SettingsScrollBody {
            SettingsGroup(
                "Notes provider",
                footer: "Runs your local CLI subscription directly — no API keys or extra billing. Grañipa never reads your credentials.",
                accessory: {
                    Button {
                        LLMProviders.invalidateExecutableCache()
                        refreshTick += 1
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(cornerRadius: 5)
                }
            ) {
                ForEach(Array(LLMProviders.all.enumerated()), id: \.element.id) { index, spec in
                    ProviderRow(
                        spec: spec,
                        isSelected: llmProvider == spec.id,
                        installedPath: resolvedPaths[spec.id],
                        onSelect: {
                            llmProvider = spec.id
                            app.refreshAIProviderHealth(force: true)
                        },
                        onTestSucceeded: {
                            if llmProvider == spec.id {
                                app.setAIProviderIssue(nil)
                            }
                        })
                    if index < LLMProviders.all.count - 1 {
                        SettingsDivider()
                    }
                }
            }

            SettingsGroup(
                "Ask & AI Notes controls",
                footer: "Applies to both Ask chats and AI Notes generation. Off keeps the simple Fast / Full toggle; Full sends the entire transcript (up to 400k chars, ~6.5h) with summary, AI notes, manual notes, and action items."
            ) {
                SettingsToggleRow(
                    title: "Manual model, effort & speed",
                    subtitle: "Choose model, reasoning effort, Codex Ultrafast tier, and Full or Part transcript.",
                    isOn: $askManualControls)
                if askManualControls, let activeSpec = LLMProviders.spec(id: llmProvider) {
                    SettingsDivider()
                    SettingsRow(
                        title: "Default model (\(activeSpec.id.capitalized))",
                        subtitle: "Leave on Default to use your CLI's configured model, or type a custom ID below."
                    ) {
                        Menu {
                            Button {
                                defaultModelDraft = ""
                                AskPreferences.setSavedModel("", for: llmProvider)
                                clampSpeedTier(for: activeSpec, model: "")
                            } label: {
                                if AskPreferences.normalizedModel(defaultModelDraft) == nil {
                                    Label("Default (CLI)", systemImage: "checkmark")
                                } else {
                                    Text("Default (CLI)")
                                }
                            }
                            if !modelMenuItems(for: activeSpec).isEmpty {
                                Divider()
                                ForEach(modelMenuItems(for: activeSpec), id: \.self) { model in
                                    Button {
                                        defaultModelDraft = model
                                        AskPreferences.setSavedModel(model, for: llmProvider)
                                        clampSpeedTier(for: activeSpec, model: model)
                                    } label: {
                                        if AskPreferences.normalizedModel(defaultModelDraft) == model {
                                            Label(model, systemImage: "checkmark")
                                        } else {
                                            Text(model)
                                        }
                                    }
                                }
                            }
                        } label: {
                            SettingsMenuLabel(
                                title: AskPreferences.normalizedModel(defaultModelDraft) ?? "Default (CLI)")
                        }
                        .neutralBorderlessMenu()
                    }
                    HStack(spacing: 8) {
                        SettingsInputContainer {
                            TextField(
                                "Custom model ID (optional)",
                                text: Binding(
                                    get: { defaultModelDraft },
                                    set: { newValue in
                                        defaultModelDraft = newValue
                                        AskPreferences.setSavedModel(newValue, for: llmProvider)
                                        clampSpeedTier(for: activeSpec, model: newValue)
                                    })
                            )
                            .font(.system(size: 12).monospaced())
                        }
                        if AskPreferences.normalizedModel(defaultModelDraft) != nil {
                            Button("Clear") {
                                defaultModelDraft = ""
                                AskPreferences.setSavedModel("", for: llmProvider)
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .granipaSecondaryControl()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)

                    if !activeSpec.supportedEfforts.isEmpty {
                        SettingsDivider()
                        SettingsRow(
                            title: "Default reasoning effort",
                            subtitle: "Overridable directly in each chat composer."
                        ) {
                            Menu {
                                ForEach(activeSpec.supportedEfforts) { level in
                                    Button {
                                        defaultEffort = level
                                        AskPreferences.setSavedEffort(level, for: llmProvider)
                                    } label: {
                                        if defaultEffort == level {
                                            Label(level.title, systemImage: "checkmark")
                                        } else {
                                            Text(level.title)
                                        }
                                    }
                                }
                            } label: {
                                SettingsMenuLabel(title: defaultEffort.title)
                            }
                            .neutralBorderlessMenu()
                        }
                    }

                    let speedTiers = activeSpec.supportedSpeedTiers(forModel: defaultModelDraft)
                    if !speedTiers.isEmpty {
                        SettingsDivider()
                        SettingsRow(
                            title: "Default speed tier",
                            subtitle: "Ultrafast delivers the lowest latency on gpt-6.2-sol and supported GPT-6 models."
                        ) {
                            Menu {
                                ForEach(speedTiers) { tier in
                                    Button {
                                        defaultSpeedTier = tier
                                        AskPreferences.setSavedSpeedTier(tier, for: llmProvider)
                                    } label: {
                                        if defaultSpeedTier == tier {
                                            Label(tier.title, systemImage: "checkmark")
                                        } else {
                                            Text(tier.title)
                                        }
                                    }
                                }
                            } label: {
                                SettingsMenuLabel(title: defaultSpeedTier.title)
                            }
                            .neutralBorderlessMenu()
                        }
                    }
                }
            }

            SettingsGroup("Speakers") {
                SettingsToggleRow(
                    title: "Identify individual speakers",
                    subtitle: "Separates remote participants into Speaker 1, 2, 3… offline after the meeting (~20 MB CoreML model).",
                    isOn: $diarizationEnabled)
                SettingsDivider()
                SettingsToggleRow(
                    title: "Infer speaker names",
                    subtitle: "Replaces generic labels when names come up in conversation.",
                    isOn: $inferSpeakerNames,
                    disabled: !diarizationEnabled)
                if !voiceprints.isEmpty {
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Remembered voices")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Text("\(voiceprints.count)")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(Theme.textTertiary)
                        }
                        ForEach(voiceprints) { vp in
                            VoiceprintRow(voiceprint: vp) {
                                try? app.database?.deleteVoiceprint(id: vp.id)
                                voiceprints.removeAll { $0.id == vp.id }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }

            SettingsGroup(
                "Vocabulary",
                footer: "Team names, clients, and product terms (comma or newline separated, up to \(Glossary.maxTerms)). Guides on-device transcription and AI notes.",
                accessory: {
                    if termCount > 0 {
                        Text(termCount == 1 ? "1 term" : "\(termCount) terms")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            ) {
                TextEditor(text: $glossaryRaw)
                    .font(.system(size: 12.5))
                    .recessedEditor(minHeight: 76, maxHeight: 130)
                    .overlay(alignment: .topLeading) {
                        if glossaryRaw.isEmpty {
                            Text("e.g. Zertyn, Grañipa, Paveto, Brian")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.textTertiary)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 12)
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(14)
            }
        }
        .task(id: refreshTick) {
            let found = await Task.detached(priority: .utility) {
                var map: [String: String] = [:]
                for spec in LLMProviders.all {
                    if let url = LLMProviders.resolveExecutable(named: spec.executableName) {
                        map[spec.id] = url.path
                    }
                }
                return map
            }.value
            guard !Task.isCancelled else { return }
            resolvedPaths = found
            voiceprints = (try? app.database?.fetchVoiceprints()) ?? []
        }
        .task(id: "\(askManualControls)|\(llmProvider)|\(refreshTick)") {
            let savedModel = AskPreferences.savedModel(for: llmProvider)
            defaultModelDraft = savedModel
            defaultEffort = AskPreferences.savedEffort(for: llmProvider)
            defaultSpeedTier = AskPreferences.savedSpeedTier(for: llmProvider, model: savedModel)
            guard askManualControls else { return }
            let pid = llmProvider
            let models = await Task.detached(priority: .utility) {
                await LLMProviders.availableModels(for: pid)
            }.value
            guard !Task.isCancelled, llmProvider == pid else { return }
            discoveredModels = models
        }
        .onChange(of: app.speakerRenameRevision) {
            voiceprints = (try? app.database?.fetchVoiceprints()) ?? []
        }
    }

    private func modelMenuItems(for spec: LLMProviderSpec) -> [String] {
        var list = discoveredModels.isEmpty ? spec.defaultModelPresets : discoveredModels
        if let saved = AskPreferences.normalizedModel(defaultModelDraft), !list.contains(saved) {
            list.insert(saved, at: 0)
        }
        return list
    }

    private func clampSpeedTier(for spec: LLMProviderSpec, model: String) {
        let allowed = spec.supportedSpeedTiers(forModel: model)
        if !allowed.contains(defaultSpeedTier) {
            defaultSpeedTier = .auto
        }
    }
}

private struct ProviderRow: View {
    let spec: LLMProviderSpec
    let isSelected: Bool
    let installedPath: String?
    let onSelect: () -> Void
    var onTestSucceeded: () -> Void = {}
    @State private var testState: TestState = .idle
    @State private var testTask: Task<Void, Never>?

    enum TestState: Equatable {
        case idle, running, ok
        case failed(String)
    }

    var body: some View {
        let installed = installedPath != nil
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    selectorAndTitle(installed: installed)
                    Spacer(minLength: 8)
                    trailingControls(installed: installed)
                }
                VStack(alignment: .leading, spacing: 10) {
                    selectorAndTitle(installed: installed)
                    trailingControls(installed: installed)
                        .padding(.leading, 26)
                }
            }

            if case .failed(let message) = testState {
                VStack(alignment: .leading, spacing: 8) {
                    Text(message)
                        .font(.system(size: 11.5))
                        .lineSpacing(2)
                        .foregroundStyle(Theme.statusFailed)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Copy sign-in command & open Terminal") {
                        let cmd = spec.id == "grok" ? "grok login" : spec.executableName
                        MeetingExporter.copyToPasteboard(cmd, toast: "Copied \"\(cmd)\" — paste in Terminal")
                        NSWorkspace.shared.open(
                            URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .granipaSecondaryControl()
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Theme.statusFailed.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                        .stroke(Theme.statusFailed.opacity(0.22), lineWidth: 1))
                .padding(.leading, 26)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(isSelected ? Color.white.opacity(0.03) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onDisappear { testTask?.cancel() }
    }

    private func selectorAndTitle(installed: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                Circle()
                    .stroke(
                        isSelected ? Theme.accent : Theme.borderHover,
                        lineWidth: isSelected ? 4.5 : 1.5)
                    .frame(width: 15, height: 15)
            }
            .frame(width: 16, height: 16)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(spec.displayName)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(installed ? Theme.statusDone : Theme.textTertiary.opacity(0.5))
                            .frame(width: 5, height: 5)
                        Text(installed ? "Installed" : "Not found")
                            .font(.system(size: 11))
                            .foregroundStyle(installed ? Theme.textSecondary : Theme.textTertiary)
                    }
                }
                if let installedPath {
                    Text(installedPath)
                        .font(.system(size: 11).monospaced())
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if let install = spec.installCommand {
                    Text(install)
                        .font(.system(size: 11).monospaced())
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private func trailingControls(installed: Bool) -> some View {
        if installed {
            switch testState {
            case .idle:
                Button("Test") { runTest() }
                    .font(.system(size: 12, weight: .medium))
                    .granipaSecondaryControl()
            case .running:
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Testing…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textSecondary)
                }
            case .ok:
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Working")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Theme.statusDone)
            case .failed:
                Button("Retry") { runTest() }
                    .font(.system(size: 12, weight: .medium))
                    .granipaSecondaryControl()
            }
        } else if let install = spec.installCommand {
            Button("Copy install") {
                MeetingExporter.copyToPasteboard(install, toast: "Install command copied")
            }
            .font(.system(size: 11.5, weight: .medium))
            .granipaSecondaryControl()
        }
    }

    private func runTest() {
        testTask?.cancel()
        testState = .running
        let spec = self.spec
        testTask = Task {
            do {
                _ = try await LLMService.generate(
                    providerID: spec.id, prompt: "Reply with exactly: OK", timeout: 120)
                guard !Task.isCancelled else { return }
                testState = .ok
                onTestSucceeded()
            } catch {
                guard !Task.isCancelled else { return }
                let raw = error.localizedDescription
                let prefix = MeetingProcessor.looksLikeAuthFailure(raw)
                    ? "Not signed in. \(spec.loginHint) " : ""
                testState = .failed(prefix + String(raw.prefix(180)))
            }
        }
    }
}

struct TemplateSettings: View {
    @Environment(AppState.self) private var app
    @Binding var drafts: EditorDrafts<MeetingTemplate>
    @State private var editingID: String?

    private var selectedTemplate: MeetingTemplate? {
        if let editingID, let match = app.templates.first(where: { $0.id == editingID }) {
            return match
        }
        return app.templates.first
    }

    var body: some View {
        SettingsScrollBody {
            SettingsGroup(
                "Note templates",
                accessory: {
                    Button {
                        let template = MeetingTemplate(
                            id: UUID().uuidString,
                            name: "New template",
                            prompt: "Describe what to extract for this meeting type.",
                            isBuiltin: false)
                        app.saveTemplate(template)
                        editingID = template.id
                    } label: {
                        Label("New template", systemImage: "plus")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(cornerRadius: 5)
                }
            ) {
                ForEach(Array(app.templates.enumerated()), id: \.element.id) { index, template in
                    let active = selectedTemplate?.id == template.id
                    Button {
                        editingID = template.id
                    } label: {
                        HStack(spacing: 8) {
                            Text(template.name)
                                .font(.system(size: 13, weight: active ? .medium : .regular))
                                .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                                .lineLimit(1)
                            Spacer()
                            if template.isBuiltin {
                                Text("Built-in")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(active ? Color.white.opacity(0.06) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(cornerRadius: 0)

                    if index < app.templates.count - 1 {
                        SettingsDivider()
                    }
                }
            }

            if let template = selectedTemplate {
                SettingsGroup("Prompt") {
                    TemplateEditor(template: draftBinding(template)) { updated in
                        app.saveTemplate(updated)
                        drafts.remove(id: updated.id)
                        editingID = updated.id
                        ToastController.shared.show("Template saved")
                    } onDelete: {
                        app.deleteTemplate(id: template.id)
                        drafts.remove(id: template.id)
                        editingID = nil
                    }
                    .id(template.id)
                }
            }
        }
    }

    private func draftBinding(_ template: MeetingTemplate) -> Binding<MeetingTemplate> {
        Binding(
            get: { drafts[template] },
            set: { drafts[template] = $0 })
    }
}

private struct TemplateEditor: View {
    @Binding var template: MeetingTemplate
    let onSave: (MeetingTemplate) -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    SettingsInputContainer {
                        TextField("Template name", text: $template.name)
                    }
                    actionButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    SettingsInputContainer {
                        TextField("Template name", text: $template.name)
                    }
                    actionButtons
                }
            }

            TextEditor(text: $template.prompt)
                .font(.system(size: 13))
                .recessedEditor(minHeight: 170)
        }
        .padding(16)
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button("Save") { onSave(template) }
                .font(.system(size: 12, weight: .semibold))
                .granipaPrimaryControl()
            if !template.isBuiltin {
                Button("Delete", role: .destructive, action: onDelete)
                    .font(.system(size: 12, weight: .medium))
                    .granipaSecondaryControl()
            }
        }
    }
}

private struct VoiceprintRow: View {
    let voiceprint: SpeakerVoiceprint
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            AvatarView(letterSource: voiceprint.name, size: 22)
            Text(voiceprint.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer()
            Text(voiceprint.sampleCount == 1 ? "1 meeting" : "\(voiceprint.sampleCount) meetings")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
            IconActionButton(
                systemImage: "xmark",
                help: "Forget voice for \(voiceprint.name)",
                size: 20,
                iconSize: 9.5,
                destructive: true,
                action: onDelete)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.surfaceInput, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Theme.borderSubtle, lineWidth: 1))
    }
}
