import SwiftUI

struct ProductivitySettings: View {
    @Environment(AppState.self) private var app
    @AppStorage("clipboardHistoryEnabled") private var clipboardEnabled = true
    @AppStorage("autoPasteEnabled") private var autoPaste = true
    @State private var confirmClearHistory = false

    var body: some View {
        SettingsScrollBody {
            SettingsGroup(
                "Clipboard history",
                footer: "Keeps the last 500 items locally. Skips concealed/transient entries (password managers), text over 1 MB, and images over 20 MB."
            ) {
                SettingsToggleRow(
                    title: "Capture clipboard history",
                    subtitle: "Record copied text and images on this Mac.",
                    isOn: $clipboardEnabled)
                .onChange(of: clipboardEnabled) { app.setClipboardCaptureEnabled(clipboardEnabled) }

                SettingsDivider()

                SettingsToggleRow(
                    title: "Paste after selecting",
                    subtitle: "Sends ⌘V to the front app. Requires Accessibility.",
                    isOn: $autoPaste)
                .onChange(of: autoPaste) {
                    if autoPaste, !PasteService.isTrusted {
                        PasteService.requestTrust()
                    }
                }

                SettingsDivider()

                SettingsRow(
                    title: "Clear saved items",
                    subtitle: "Removes all clipboard history and cached images."
                ) {
                    Button("Clear history…", role: .destructive) {
                        confirmClearHistory = true
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.statusListening)
                    .granipaSecondaryControl()
                }
            }

            SettingsGroup(
                "Utilities",
                footer: "Change these shortcuts in Settings → Shortcuts."
            ) {
                SettingsRow(
                    title: "Text capture (OCR)",
                    subtitle: "Select part of the screen and its text is copied. Needs Screen Recording."
                ) {
                    shortcut(.ocr)
                }
                SettingsDivider()
                SettingsRow(
                    title: "Emoji & Symbols",
                    subtitle: "Opens the macOS emoji picker in the app you are using."
                ) {
                    shortcut(.emoji)
                }
            }
        }
        .alert("Clear clipboard history?", isPresented: $confirmClearHistory) {
            Button("Clear all", role: .destructive) {
                guard let db = app.database else { return }
                let paths = (try? db.clearClipboardItems()) ?? []
                ImageCache.shared.evictAll()
                if !paths.isEmpty {
                    Task.detached(priority: .utility) {
                        ClipboardMonitor.removeImageFiles(paths)
                    }
                }
                ToastController.shared.show("Clipboard history cleared")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All saved clipboard entries and cached images will be permanently removed.")
        }
    }
}

@MainActor private func shortcut(_ item: ExtraShortcut) -> some View {
    Text(WindowShortcuts.chordLabel(for: item))
        .shortcutKeys()
        .foregroundStyle(Theme.textSecondary)
}

struct WindowSettings: View {
    @AppStorage("windowSnappingEnabled") private var snapping = true
    @AppStorage("globalMacroKey") private var globalMacroKeyRaw = WindowHyperKey.off.rawValue
    @State private var conflictingApp: String?

    var body: some View {
        let _ = globalMacroKeyRaw
        SettingsScrollBody {
            SettingsGroup(
                "Window snapping",
                footer: "If a window is already parked left or right, snapping another fills the remaining space. Shortcuts live in Settings → Shortcuts."
            ) {
                SettingsToggleRow(
                    title: "Enable window snapping",
                    subtitle: "Snap windows to halves, quarters, thirds, center, or maximize.",
                    isOn: $snapping)
                .onChange(of: snapping) { WindowManager.shared.setEnabled(snapping) }

                if WindowHyperKey.current == .off, let conflictingApp {
                    SettingsNotice(
                        text: "\(conflictingApp) is running and owns ⌃⌥. Set a macro key in Shortcuts or quit that app."
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
        }
        .onAppear {
            let knownConflicts = [
                "com.knollsoft.Rectangle": "Rectangle",
                "com.knollsoft.Hookshot": "Rectangle Pro",
                "com.divisiblebyzero.Spectacle": "Spectacle",
            ]
            conflictingApp = NSWorkspace.shared.runningApplications
                .compactMap { $0.bundleIdentifier.flatMap { knownConflicts[$0] } }
                .first
        }
    }
}
