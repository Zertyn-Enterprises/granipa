import SwiftUI

struct MainWindow: View {
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("onboardingCompleted") private var onboardingCompleted = false
    @State private var isWideWindow =
        ShellLayout.defaultWindowWidth >= ShellLayout.inspectorBreakWidth
    @State private var inspectorOverride: Bool?
    @State private var settingsSession = SettingsSessionStore()
    @State private var settingsReturn: AppNavigation.SettingsReturn?

    private var showsSettings: Bool { app.sidebarDestination == .settings }

    private var effectiveWindowWidth: CGFloat {
        isWideWindow ? ShellLayout.inspectorBreakWidth : ShellLayout.inspectorBreakWidth - 1
    }

    private static func looksLikePermissionIssue(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("permission") || lower.contains("denied")
            || lower.contains("not authorized") || lower.contains("privacy")
    }

    private static func looksLikeAIIssue(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("settings → ai") || lower.contains("grok")
            || lower.contains("claude") || lower.contains("codex")
            || lower.contains("gemini") || lower.contains("notes failed")
            || lower.contains("sign in") || lower.contains("logged in")
            || lower.contains("enhance")
    }

    /// Fixture launches skip the welcome window in-process. They must not
    /// write `onboardingCompleted` — cfprefsd ignores CFFIXED_USER_HOME.
    nonisolated static func shouldPresentOnboarding(completed: Bool, fixtureActive: Bool) -> Bool {
        !fixtureActive && !completed
    }

    private var inspectorKind: InspectorContentKind {
        AppNavigation.inspectorKind(
            destination: app.sidebarDestination,
            dictationShowsInspector: AppNavigation.dictationShowsInspector(app.dictation.phase),
            windowWidth: effectiveWindowWidth,
            meetingSelected: app.sidebarDestination != .dictation && app.selectedMeeting != nil)
    }

    private var inspectorPresentation: InspectorPresentation {
        ShellLayout.presentation(
            windowWidth: effectiveWindowWidth,
            userExpanded: inspectorOverride,
            kind: inspectorKind)
    }

    private var inspectorToggleHelp: String {
        if !AppNavigation.inspectorToggleEnabled(kind: inspectorKind) {
            return "Inspector unavailable"
        }
        return inspectorPresentation == .hidden ? "Show inspector" : "Hide inspector"
    }

    var body: some View {
        HStack(spacing: 0) {
            if showsSettings {
                SettingsSidebar(
                    selection: settingsSession.section,
                    isRecording: app.recorder.isRecording,
                    select: { settingsSession.section = $0 },
                    onBack: leaveEmbeddedSettings)
                    .frame(width: ShellLayout.sidebarWidth)
            } else {
                SidebarView()
                    .frame(width: ShellLayout.sidebarWidth)
                    .background(Theme.sidebarBg)
            }

            Rectangle()
                .fill(Theme.border)
                .frame(width: 1)

            if showsSettings {
                SettingsView(session: settingsSession)
            } else {
                contentColumn
            }

            if inspectorPresentation == .column {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 1)
                InspectorPane(kind: inspectorKind)
                    .frame(width: ShellLayout.inspectorColumnWidth)
            }
        }
        .background(Theme.canvasBg)
        .overlay(alignment: .trailing) {
            if inspectorPresentation == .overlay {
                InspectorPane(kind: inspectorKind)
                    .frame(minWidth: ShellLayout.inspectorOverlayMinWidth)
                    .frame(width: ShellLayout.inspectorColumnWidth)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Theme.strokeStrong).frame(width: 1)
                    }
                    .shadow(color: .black.opacity(0.42), radius: 24, x: -8)
            }
        }
        .environment(\.openAISettings) {
            openEmbeddedSettings(section: .ai)
        }
        .sheet(isPresented: Binding(
            get: { app.showGlobalAsk },
            set: { app.showGlobalAsk = $0 })
        ) {
            let folder = app.selectedFolderID.flatMap { id in app.folders.first { $0.id == id } }
            let scoped = folder.map { f in app.meetings.filter { $0.folderID == f.id } } ?? app.meetings
            LibraryAskSheet(
                scopeTitle: folder?.name ?? "All meetings",
                folderID: folder?.id,
                meetings: scoped)
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .frame(
            minWidth: ShellLayout.minWidth,
            idealWidth: ShellLayout.defaultWindowWidth,
            minHeight: ShellLayout.minHeight,
            idealHeight: ShellLayout.defaultWindowHeight)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width >= ShellLayout.inspectorBreakWidth
        } action: { wide in
            if isWideWindow != wide {
                isWideWindow = wide
            }
        }
        .onChange(of: app.sidebarDestination) { old, new in
            if new == .settings,
                let snap = AppNavigation.SettingsReturn.snapshot(
                    destination: old,
                    selectedMeetingID: app.selectedMeetingID,
                    selectedFolderID: app.selectedFolderID,
                    libraryFilter: AppNavigation.activeLibraryFilter(
                        destination: old, stored: app.homeLibraryFilter))
            {
                settingsReturn = snap
            }
        }
        .toolbar {
            if AppNavigation.showsInspectorToggle(destination: app.sidebarDestination) {
                Button {
                    inspectorOverride = inspectorPresentation == .hidden
                } label: {
                    Image(systemName: "sidebar.trailing")
                }
                .disabled(!AppNavigation.inspectorToggleEnabled(kind: inspectorKind))
                .help(inspectorToggleHelp)
                .accessibilityLabel(inspectorToggleHelp)
            }
        }
        .onChange(of: app.recorder.isRecording) {
            if app.recorder.isRecording {
                CaptionsOverlayController.shared.resetDismissed()
                openWindow(id: "recording-hud")
            } else {
                // Never leave a floating system-wide overlay stuck on screen after recording ends;
                // post-meeting progress lives inside the sidebar and meeting view.
                dismissWindow(id: "recording-hud")
            }
        }
        .onChange(of: app.processingMeetingID) {
            if app.processingMeetingID == nil, !app.recorder.isRecording {
                dismissWindow(id: "recording-hud")
            }
        }
        .alert(
            "Error",
            isPresented: Binding(
                get: { app.loadError != nil },
                set: { if !$0 { app.loadError = nil } })
        ) {
            if let error = app.loadError, Self.looksLikeAIIssue(error) {
                Button("Open AI Settings") {
                    app.loadError = nil
                    openEmbeddedSettings(section: .ai)
                }
            } else if let error = app.loadError, Self.looksLikePermissionIssue(error) {
                Button("Open Settings") {
                    app.loadError = nil
                    openEmbeddedSettings(section: .permissions)
                }
            }
            Button("OK", role: .cancel) { app.loadError = nil }
        } message: {
            Text(app.loadError ?? "")
        }
        .onAppear {
            #if DEBUG
            let fixtureActive = V2FixtureRuntime.isActive
            #else
            let fixtureActive = false
            #endif
            if Self.shouldPresentOnboarding(
                completed: onboardingCompleted, fixtureActive: fixtureActive)
            {
                openWindow(id: "onboarding")
            }
        }
    }

    private var contentColumn: some View {
        let detectedApp = app.recorder.isRecording ? nil : app.detector.detectedApp
        return VStack(spacing: 0) {
            if let appName = detectedApp {
                detectionBanner(appName: appName)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .top).combined(with: .opacity)
                    )
            }
            Group {
                if app.sidebarDestination == .dictation {
                    DictationHistoryView()
                } else if let meeting = app.selectedMeeting {
                    MeetingDetailView(
                        meeting: meeting,
                        preferNotes: AppNavigation.activeLibraryFilter(
                            destination: app.sidebarDestination,
                            stored: app.homeLibraryFilter) == .notes
                    )
                    .id(meeting.id)
                } else {
                    switch app.sidebarDestination {
                    case .home, .meetings, .notes, .files:
                        HomeView()
                    case .dictation:
                        DictationHistoryView()
                    case .settings:
                        EmptyView()
                    }
                }
            }
        }
        .animation(
            reduceMotion ? nil : .easeOut(duration: Theme.motionNormal),
            value: detectedApp)
        .frame(maxWidth: .infinity)
        .background(Theme.canvasBg)
    }

    private func detectionBanner(appName: String) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Theme.statusDone)
                .frame(width: 7, height: 7)
            Text("\(appName) is in a call")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Button("Record") {
                app.startRecordingFromDetection()
            }
            .font(.system(size: 12, weight: .semibold))
            .granipaPrimaryControl()
            Button("Dismiss") {
                app.detector.dismiss()
            }
            .font(.system(size: 12, weight: .medium))
            .granipaSecondaryControl()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 9)
        .background(Theme.surfaceCard)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }

    private func openEmbeddedSettings(section: SettingsSection? = nil) {
        if let section {
            settingsSession.section = section
        }
        app.sidebarDestination = .settings
    }

    private func leaveEmbeddedSettings() {
        let restored = AppNavigation.leaveSettings(settingsReturn)
        app.sidebarDestination = restored.destination
        app.selectedMeetingID = restored.selectedMeetingID
        app.selectedFolderID = restored.selectedFolderID
        app.homeLibraryFilter = restored.libraryFilter
    }
}

extension EnvironmentValues {
    @Entry var openAISettings: (() -> Void)?
}
