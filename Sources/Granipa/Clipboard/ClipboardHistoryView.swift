import AppKit
import SwiftUI

struct ClipboardHistoryView: View {
    @Environment(AppState.self) private var app
    let onClose: (@escaping @MainActor @Sendable () -> Void) -> Void

    @State private var items: [ClipboardItem] = []
    @State private var groups: [(day: Date, items: [ClipboardItem])] = []
    @State private var search = ""
    @State private var filter: ClipboardItemType?
    @State private var selectedID: String?
    @State private var targetApp: String?
    @State private var searchDebounce: Task<Void, Never>?
    @State private var reloadTask: Task<Void, Never>?
    @State private var confirmClearAll = false
    @FocusState private var searchFocused: Bool

    private var activeSelectedID: String? {
        if let selectedID, items.contains(where: { $0.id == selectedID }) {
            return selectedID
        }
        return items.first?.id
    }

    private var selected: ClipboardItem? {
        guard let id = activeSelectedID else { return nil }
        return items.first { $0.id == id }
    }

    var body: some View {
        let currentSelected = selected
        let currentSelectedID = currentSelected?.id
        VStack(spacing: 0) {
            header(selected: currentSelected)
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 0) {
                list(selectedID: currentSelectedID)
                    .frame(width: 308)
                Rectangle().fill(Theme.border).frame(width: 1)
                preview(item: currentSelected)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Rectangle().fill(Theme.border).frame(height: 1)
            footer(selected: currentSelected)
        }
        .frame(width: 820, height: 480)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Theme.canvasBg.opacity(0.80)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusOverlay, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusOverlay, style: .continuous)
                .stroke(Theme.overlayStroke, lineWidth: 1))
        .preferredColorScheme(.dark)
        .onAppear {
            reload(selectFirst: true)
            searchFocused = true
            // The panel is non-activating, so the frontmost app is the paste target.
            let frontmost = NSWorkspace.shared.frontmostApplication
            targetApp =
                frontmost?.bundleIdentifier == Bundle.main.bundleIdentifier
                ? nil : frontmost?.localizedName
        }
        .onDisappear {
            searchDebounce?.cancel()
            reloadTask?.cancel()
        }
        .onExitCommand { onClose({}) }
        .alert("Clear clipboard history?", isPresented: $confirmClearAll) {
            Button("Clear all", role: .destructive) { clearAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All saved clipboard entries and cached images will be permanently removed.")
        }
    }

    private func header(selected: ClipboardItem?) -> some View {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(Theme.textTertiary)
                    TextField("Search clipboard history…", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(Theme.textPrimary)
                        .focused($searchFocused)
                        .onChange(of: search) {
                            searchDebounce?.cancel()
                            searchDebounce = Task {
                                try? await Task.sleep(for: .milliseconds(120))
                                guard !Task.isCancelled else { return }
                                reload(selectFirst: false)
                            }
                        }
                        .onKeyPress(.downArrow) {
                            moveSelection(1)
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            moveSelection(-1)
                            return .handled
                        }
                        .onKeyPress(.return) {
                            if let selected { copy(selected) }
                            return .handled
                        }
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                    Text("\(items.count)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.fillSubtle, in: Capsule(style: .continuous))
                }
                HStack(spacing: 6) {
                    filterChip("All", type: nil, icon: "tray.full")
                    filterChip("Text", type: .text, icon: "doc.text")
                    filterChip("Links", type: .link, icon: "link")
                    filterChip("Images", type: .image, icon: "photo")
                    filterChip("Files", type: .file, icon: "doc")
                    Spacer()
                }
            }
            .padding(.horizontal, Theme.spaceL)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .background(Color.white.opacity(0.02))
            .onChange(of: filter) { reload(selectFirst: false) }
    }

    private func filterChip(_ label: String, type: ClipboardItemType?, icon: String) -> some View {
        let active = filter == type
        return Button {
            filter = type
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: active ? .medium : .regular))
                .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    active ? Color.white.opacity(0.11) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 6)
        .accessibilityLabel("Filter: \(label)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func list(selectedID activeID: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(groups, id: \.day) { group in
                        Text(Theme.dayHeader(group.day).uppercased())
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 10)
                            .padding(.top, 11)
                            .padding(.bottom, 3)
                        ForEach(group.items) { item in
                            ClipboardRow(item: item, isSelected: item.id == activeID)
                                .id(item.id)
                                .onTapGesture {
                                    selectedID = item.id
                                    if NSApp.currentEvent?.clickCount == 2 {
                                        copy(item)
                                    }
                                }
                                .contextMenu {
                                    Button("Copy") { copy(item) }
                                    Button("Delete", role: .destructive) { delete(item) }
                                }
                        }
                    }
                    if items.isEmpty {
                        Text(search.isEmpty ? "Clipboard history is empty." : "No matches.")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(16)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .onChange(of: selectedID) {
                if let selectedID {
                    proxy.scrollTo(selectedID)
                }
            }
        }
    }

    private func preview(item: ClipboardItem?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let item {
                    if item.type == .image {
                        ClipboardImagePreview(path: item.imagePath)
                    } else {
                        ScrollView {
                            Text(Self.previewText(item.textContent ?? ""))
                                .font(.system(size: 14.5))
                                .lineSpacing(3.5)
                                .foregroundStyle(Theme.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                        }
                    }
                } else {
                    Spacer()
                }
            }
            .frame(maxHeight: .infinity)

            if let item {
                infoPanel(for: item)
            }
        }
    }

    private func infoPanel(for item: ClipboardItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Information")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            infoRow("Source", item.sourceApp ?? "Unknown")
            infoRow("Content type", item.type.rawValue.capitalized)
            if let width = item.width, let height = item.height {
                infoRow("Dimensions", "\(width)×\(height)")
            }
            if let size = item.sizeBytes {
                infoRow(
                    item.type == .image ? "Image size" : "Size",
                    ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
            }
            infoRow("Copied", item.createdAt.formatted(.relative(presentation: .named)))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fillHover)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
            Spacer()
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
    }

    private func footer(selected: ClipboardItem?) -> some View {
        HStack(spacing: 8) {
            Text("Clipboard")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            Spacer()
            HStack(spacing: 6) {
                Text(autoPasteEnabled ? (targetApp.map { "Paste to \($0)" } ?? "Paste") : "Copy")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                KeycapBadge(label: "⏎")
                Text("Close")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.leading, 4)
                KeycapBadge(label: "Esc")
            }
            Rectangle().fill(Theme.border).frame(width: 1, height: 14)
                .padding(.horizontal, 2)
            Menu("Actions") {
                Button("Delete selected", role: .destructive) {
                    if let selected { delete(selected) }
                }
                .disabled(selected == nil)
                Button("Clear all history…", role: .destructive) { confirmClearAll = true }
                    .disabled(items.isEmpty)
            }
            .menuStyle(.borderlessButton)
            .tint(Theme.textPrimary)
            .font(.system(size: 12, weight: .medium))
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// SwiftUI lays out a Text in full, so a huge clip would stall the panel;
    /// Copy still uses the full stored text.
    static func previewText(_ text: String, limit: Int = 20_000) -> String {
        let head = text.prefix(limit)
        return head.endIndex == text.endIndex ? text : head + "…"
    }

    // MARK: - Actions

    private var autoPasteEnabled: Bool {
        UserDefaults.standard.object(forKey: "autoPasteEnabled") as? Bool ?? true
    }

    private func reload(selectFirst: Bool) {
        reloadTask?.cancel()
        guard let db = app.database else { return }
        let query = search
        let typeFilter = filter
        reloadTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                let fetched = (try? db.fetchClipboardItems(search: query, type: typeFilter)) ?? []
                let grouped = Dictionary(grouping: fetched) {
                    Calendar.current.startOfDay(for: $0.createdAt)
                }
                let sortedGroups = grouped
                    .sorted { $0.key > $1.key }
                    .map { (day: $0.key, items: $0.value.sorted { $0.createdAt > $1.createdAt }) }
                return (fetched, sortedGroups)
            }.value
            guard !Task.isCancelled else { return }
            items = result.0
            groups = result.1
            if selectFirst || !items.contains(where: { $0.id == selectedID }) {
                selectedID = items.first?.id
            }
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        let activeID = activeSelectedID
        let currentIndex = items.firstIndex { $0.id == activeID } ?? 0
        let next = min(max(currentIndex + delta, 0), items.count - 1)
        selectedID = items[next].id
    }

    private func copy(_ item: ClipboardItem) {
        let pasteboard = NSPasteboard.general
        switch item.type {
        case .image:
            guard let path = item.imagePath,
                let data = FileManager.default.contents(atPath: path)
            else {
                ToastController.shared.show("Image file is no longer on disk", style: .warning)
                return
            }
            pasteboard.clearContents()
            pasteboard.setData(data, forType: .png)
        case .file:
            let urls = (item.textContent ?? "")
                .split(separator: "\n")
                .map { URL(fileURLWithPath: String($0)) as NSURL }
            pasteboard.clearContents()
            pasteboard.writeObjects(urls)
        case .text, .link:
            pasteboard.clearContents()
            pasteboard.setString(item.textContent ?? "", forType: .string)
        }
        if autoPasteEnabled {
            let appName = targetApp
            onClose {
                if PasteService.pasteToFrontmostApp() {
                    ToastController.shared.show(appName.map { "Pasted to \($0)" } ?? "Pasted")
                } else {
                    ToastController.shared.show(
                        "Copied — grant Accessibility to auto-paste", style: .warning)
                }
            }
        } else {
            onClose {
                ToastController.shared.show("Copied to clipboard")
            }
        }
    }

    private func delete(_ item: ClipboardItem) {
        guard let db = app.database else { return }
        if let path = try? db.deleteClipboardItem(id: item.id) {
            ImageCache.shared.evict(paths: [path])
            Task.detached(priority: .utility) {
                ClipboardMonitor.removeImageFiles([path])
            }
        }
        reload(selectFirst: false)
    }

    private func clearAll() {
        guard let db = app.database else { return }
        let paths = (try? db.clearClipboardItems()) ?? []
        ImageCache.shared.evictAll()
        items = []
        groups = []
        selectedID = nil
        if !paths.isEmpty {
            Task.detached(priority: .utility) {
                ClipboardMonitor.removeImageFiles(paths)
            }
        }
    }
}

private struct ClipboardImagePreview: View {
    let path: String?
    @State private var image: NSImage?
    @State private var missing = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(16)
            } else if missing || path == nil {
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 26))
                        .foregroundStyle(Theme.textTertiary)
                    Text("Image file missing")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: path) {
            guard let path else {
                image = nil
                missing = true
                return
            }
            if let cached = ImageCache.shared.cachedPreview(for: path) {
                image = cached
                missing = false
                return
            }
            if ImageCache.shared.isKnownMissing(path) {
                image = nil
                missing = true
                return
            }
            image = nil
            missing = false
            let loaded = await ImageCache.shared.loadPreview(for: path)
            guard !Task.isCancelled else { return }
            image = loaded
            missing = loaded == nil
        }
    }
}

private struct ClipboardRow: View {
    let item: ClipboardItem
    let isSelected: Bool
    @State private var loadedThumb: NSImage?

    private var icon: String {
        switch item.type {
        case .text: return "doc.text"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        }
    }

    private var title: String {
        switch item.type {
        case .image:
            if let width = item.width, let height = item.height {
                return "Image (\(width)×\(height))"
            }
            return "Image"
        case .file:
            let first = (item.textContent ?? "").split(separator: "\n").first.map(String.init) ?? ""
            return (first as NSString).lastPathComponent
        case .text, .link:
            return ClipboardHistoryView.previewText(item.textContent ?? "", limit: 300)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
        }
    }

    var body: some View {
        let thumb = loadedThumb ?? (item.type == .image ? item.imagePath.flatMap { ImageCache.shared.cachedThumbnail(for: $0) } : nil)
        HStack(spacing: 9) {
            if let image = thumb {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textTertiary)
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 9)
        .background(
            isSelected ? Color.white.opacity(0.09) : .clear,
            in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
        .hoverHighlight(cornerRadius: Theme.radiusS)
        .contentShape(Rectangle())
        .task(id: item.imagePath) {
            guard item.type == .image, let path = item.imagePath else { return }
            if let cached = ImageCache.shared.cachedThumbnail(for: path) {
                loadedThumb = cached
                return
            }
            let image = await ImageCache.shared.loadThumbnail(for: path)
            guard !Task.isCancelled else { return }
            loadedThumb = image
        }
    }
}
