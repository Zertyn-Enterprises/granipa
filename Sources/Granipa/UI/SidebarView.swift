import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var app
    @FocusState private var searchFocused: Bool
    @State private var showNewFolder = false
    @State private var showOrganizer = false
    @State private var newFolderName = ""
    @State private var newFolderTeam = ""
    @State private var renamingFolder: Folder?
    @State private var renameText = ""

    private var highlight: SidebarHighlight {
        AppNavigation.highlight(
            destination: app.sidebarDestination,
            selectedFolderID: app.selectedFolderID)
    }

    var body: some View {
        @Bindable var app = app
        let currentHighlight = highlight
        let counts = MeetingLibrary.folderCounts(from: app.meetings)
        let folderGroups = groupedFolders
        VStack(alignment: .leading, spacing: 2) {
            Color.clear.frame(height: 32)

            brand
                .padding(.bottom, 12)

            searchField
                .padding(.bottom, 6)

            Group {
                if app.recorder.isRecording { liveRecordingPill } else { recordButton }
            }
            .padding(.bottom, 6)

            askButton
                .padding(.bottom, 14)

            ForEach(SidebarDestination.appDestinations, id: \.self) { destination in
                SideItem(
                    title: destination.title,
                    icon: destination.icon,
                    isActive: currentHighlight == .destination(destination),
                    accessory: badge(for: destination)
                ) {
                    app.reveal(destination)
                }
                .help(badgeHelp(for: destination))
                .accessibilityLabel(destination.title)
            }

            foldersHeader
                .padding(.top, 20)
                .padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(folderGroups, id: \.team) { group in
                        if let team = group.team {
                            Text(team)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.top, 10)
                                .padding(.bottom, 2)
                        }
                        ForEach(group.folders) { folder in
                            SideItem(
                                title: folder.name,
                                icon: "folder",
                                isActive: currentHighlight == .folder(folder.id),
                                indented: group.team != nil,
                                quiet: true,
                                dotColor: Theme.avatarColor(for: folder.name),
                                accessory: counts[folder.id, default: 0] > 0
                                    ? "\(counts[folder.id, default: 0])" : nil
                            ) {
                                app.revealFolder(id: folder.id)
                            }
                            .help(folder.name)
                            .accessibilityLabel(folder.name)
                            .contextMenu {
                                Button("Project notes") { app.showProjectNotes(folder.id) }
                                Button("Project tasks") { app.showProjectTasks(folder.id) }
                                Divider()
                                Button("Rename") {
                                    renameText = folder.name
                                    renamingFolder = folder
                                }
                                Button("Delete", role: .destructive) {
                                    app.deleteFolder(id: folder.id)
                                }
                            }
                        }
                    }
                    let pending = app.organizerReviews.count
                    if pending > 0 {
                        SideItem(title: "Suggestions", icon: "tray", isActive: showOrganizer,
                                 quiet: true, accessory: String(pending)) { showOrganizer = true }
                            .help("Meetings that could go in a project")
                    }
                    if app.folders.isEmpty {
                        SideItem(
                            title: "New project",
                            icon: "plus",
                            isActive: false,
                            dimmed: true
                        ) {
                            showNewFolder = true
                        }
                        .accessibilityLabel("Add project")
                    }
                }
            }
            .scrollIndicators(.hidden)

            Spacer(minLength: 8)

            if app.processingMeetingID != nil || !app.enhancingMeetingIDs.isEmpty {
                processingPill
                    .padding(.bottom, 8)
            }

            Rectangle()
                .fill(Theme.borderSubtle)
                .frame(height: 1)
                .padding(.horizontal, 4)
                .padding(.bottom, 6)

            Button {
                app.sidebarDestination = .settings
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13.5, weight: .regular))
                        .frame(width: 20, height: 18)
                    Text("Settings")
                        .font(.system(size: 13, weight: .regular))
                    Spacer()
                    KeycapBadge(label: "⌘,")
                }
                .foregroundStyle(Theme.textSecondary)
                .padding(.vertical, 7)
                .padding(.horizontal, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFadeButtonStyle())
            .hoverHighlight(cornerRadius: Theme.radiusS)
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 11)
        .padding(.bottom, 10)
        .sheet(isPresented: $showOrganizer) { OrganizerView() }
        .onChange(of: app.searchQuery) { _, newValue in
            guard MeetingLibrary.isSearching(newValue) else { return }
            if app.selectedMeetingID != nil {
                app.selectedMeetingID = nil
            }
            if app.sidebarDestination != .home {
                app.sidebarDestination = .home
            }
        }
        .alert("New project", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            TextField("Team (optional)", text: $newFolderTeam)
            Button("Create") {
                app.createFolder(
                    name: newFolderName,
                    team: newFolderTeam.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? nil : newFolderTeam)
                newFolderName = ""
                newFolderTeam = ""
            }
            Button("Cancel", role: .cancel) {
                newFolderName = ""
                newFolderTeam = ""
            }
        }
        .alert(
            "Rename project",
            isPresented: Binding(
                get: { renamingFolder != nil },
                set: { if !$0 { renamingFolder = nil } })
        ) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let folder = renamingFolder, !trimmed.isEmpty {
                    app.renameFolder(id: folder.id, name: trimmed)
                }
                renamingFolder = nil
            }
            Button("Cancel", role: .cancel) { renamingFolder = nil }
        }
    }

    private func badge(for destination: SidebarDestination) -> String? {
        switch destination {
        case .tasks: app.tasksDue > 0 ? "\(app.tasksDue)" : nil
        default: nil
        }
    }

    private func badgeHelp(for destination: SidebarDestination) -> String {
        guard badge(for: destination) != nil else { return "" }
        return app.tasksDue == 1 ? "1 task for today or overdue" : "\(app.tasksDue) tasks for today or overdue"
    }

    private var liveRecordingPill: some View {
        let hasWarning = app.recorder.captureWarningText != nil
        let color = hasWarning ? Theme.statusFailed : Theme.statusListening
        return Button {
            if let id = app.recorder.meetingID {
                app.sidebarDestination = .home
                app.selectedMeetingID = id
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(color)
                    .frame(width: 6.5, height: 6.5)
                Text(hasWarning ? "Check audio" : "Recording")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let started = app.recorder.startedAt {
                    RecordingTimer(startedAt: started)
                        .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                color.opacity(0.10),
                in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                    .stroke(color.opacity(0.26), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: Theme.radiusS)
        .help(app.recorder.captureWarningText ?? "Return to live recording")
    }

    private var recordButton: some View {
        Button { app.startRecording() } label: {
            Label("Record", systemImage: "record.circle")
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity)
        }
        .granipaPrimaryControl()
        .disabled(app.recordBlocked != nil)
        .help(app.recordBlocked ?? "Record a meeting")
    }

    private var processingPill: some View {
        let activeID = app.processingMeetingID ?? app.enhancingMeetingIDs.first
        let progress = app.processingMeetingID.flatMap { app.processingProgress(for: $0) }
        let started = activeID.flatMap { app.workStartedAt(for: $0) }
        let canCancel = activeID.map { app.enhancingMeetingIDs.contains($0) } ?? false
        let stageTitle = app.processingMeetingID.flatMap { app.processingStage(for: $0)?.title }
            ?? "Writing notes…"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Button {
                    if let id = activeID {
                        app.sidebarDestination = .home
                        app.selectedMeetingID = id
                    }
                } label: {
                    HStack(spacing: 7) {
                        PixelGridLoader(variant: .drive, cellSize: 2.6, gap: 1.0, color: Theme.accentLight)
                        ThinkingShimmer(text: stageTitle, fontSize: 11.5)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if let progress, progress > 0 {
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
                                .foregroundStyle(Theme.textTertiary)
                        } else if let started {
                            ElapsedClockText(since: started, fontSize: 10.5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if canCancel, let activeID {
                    IconActionButton(
                        systemImage: "stop.fill",
                        help: "Stop writing notes",
                        size: 18,
                        iconSize: 7.5,
                        destructive: true
                    ) {
                        app.cancelEnhancement(meetingID: activeID)
                    }
                }
            }
            if let progress {
                ThinProgressBar(
                    progress: progress,
                    trackColor: Color.white.opacity(0.08),
                    height: 2,
                    minWidth: 3)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            Theme.surfaceCard,
            in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
                .allowsHitTesting(false))
    }

    private var brand: some View {
        HStack(spacing: 8) {
            GranipaBrandMark()
            Text("Grañipa")
                .font(.system(size: 14.5, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel("Grañipa")
    }

    private var foldersHeader: some View {
        HStack(spacing: 6) {
            Text("Projects")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            Spacer(minLength: 0)
            Menu {
                Button("New project…") { showNewFolder = true }
                Button("Organize past meetings…") { showOrganizer = true }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .neutralBorderlessMenu(tint: Theme.textSecondary)
            .fixedSize()
            .help("Add or organize projects")
            .accessibilityLabel("Add or organize projects")
        }
        .padding(.leading, 9)
        .padding(.trailing, 3)
    }

    private var askButton: some View {
        let scope = app.askScope
        return Button { app.askAcrossMeetings() } label: {
            HStack(spacing: 7) {
                Image(systemName: "sparkles").font(.system(size: 12.5, weight: .semibold))
                Text(scope.label).font(.system(size: 13, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
        }
        .granipaAskControl()
        .keyboardShortcut("j", modifiers: .command)
        .disabled(scope.blocked != nil)
        .help(scope.help)
    }

    private var searchField: some View {
        @Bindable var app = app
        return SearchFieldBar(
            placeholder: "Search",
            text: $app.searchQuery,
            shortcut: "⌘K",
            focus: $searchFocused
        )
        .background {
            Button("Search Grañipa") {
                searchFocused = true
                if app.sidebarDestination != .home {
                    app.sidebarDestination = .home
                }
                app.selectedMeetingID = nil
            }
            .keyboardShortcut("k", modifiers: .command)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private var groupedFolders: [(team: String?, folders: [Folder])] {
        let grouped = Dictionary(grouping: app.folders) { $0.team }
        return grouped
            .sorted { ($0.key ?? "") < ($1.key ?? "") }
            .map { (team: $0.key, folders: $0.value.sorted { $0.name < $1.name }) }
    }
}

private struct GranipaBrandMark: View {
    var body: some View {
        HStack(alignment: .center, spacing: 1.8) {
            Capsule().fill(.white.opacity(0.95)).frame(width: 1.8, height: 5.5)
            Capsule().fill(.white.opacity(0.95)).frame(width: 1.8, height: 10)
            Capsule().fill(.white.opacity(0.95)).frame(width: 1.8, height: 6.5)
            Capsule().fill(.white.opacity(0.95)).frame(width: 1.8, height: 11.5)
        }
        .frame(width: 22, height: 22)
        .background(
            Theme.accent,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct SideItem: View {
    let title: String
    let icon: String
    let isActive: Bool
    var indented = false
    var dimmed = false
    var quiet = false
    var dotColor: Color? = nil
    var accessory: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let dotColor {
                    Circle()
                        .fill(dotColor.opacity(isActive ? 0.95 : 0.7))
                        .frame(width: 6, height: 6)
                        .frame(width: 20, height: 18)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 13.5, weight: isActive ? .medium : .regular))
                        .foregroundStyle(iconColor)
                        .frame(width: 20, height: 18)
                }
                Text(title)
                    .font(.system(size: 13, weight: isActive ? .medium : .regular))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let accessory {
                    Text(accessory)
                        .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(isActive ? Theme.textSecondary : Theme.textTertiary)
                }
            }
            .padding(.vertical, 6.5)
            .padding(.horizontal, 9)
            .padding(.leading, indented ? 12 : 0)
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
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var iconColor: Color {
        if dimmed || (quiet && !isActive) { return Theme.textTertiary }
        return isActive ? Theme.textPrimary : Theme.textSecondary
    }

    private var textColor: Color {
        if dimmed || (quiet && !isActive) { return Theme.textTertiary }
        return isActive ? Theme.textPrimary : Theme.textSecondary
    }
}
