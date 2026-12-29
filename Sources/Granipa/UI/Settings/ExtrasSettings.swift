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
                footer: "Bind shortcuts for Clipboard, OCR, and Emoji in Settings → Shortcuts."
            ) {
                SettingsRow(
                    title: "Text capture (OCR)",
                    subtitle: "Recognizes screen regions into your clipboard. Uses Screen Recording permission."
                ) {
                    EmptyView()
                }
                SettingsDivider()
                SettingsRow(
                    title: "Emoji & Symbols",
                    subtitle: "Triggers macOS character picker (⌃⌘Space) in the front app."
                ) {
                    EmptyView()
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

struct MouseSettings: View {
    private let module = OpenLogiModule.shared
    @State private var logiOptionsRunning = false
    @State private var confirmRemove = false

    var body: some View {
        SettingsScrollBody {
            SettingsGroup(
                "Logitech mouse",
                footer: "OpenLogi is a separate open-source app, not made by Grañipa or Logitech. It needs its own Accessibility and Input Monitoring permissions. It downloads mouse images from the internet; you can turn that off in its settings."
            ) {
                SettingsRow(
                    title: "OpenLogi",
                    subtitle: module.installedVersion.map { "Version \($0) is installed." }
                        ?? "Remap buttons, gestures, DPI and scrolling without Logi Options+. Downloads 24 MB from GitHub."
                ) {
                    HStack(spacing: 8) {
                        if module.isInstalling {
                            ProgressView().controlSize(.small)
                            Text("Installing…")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textTertiary)
                        } else if module.installedVersion != nil {
                            Button("Remove…", role: .destructive) { confirmRemove = true }
                                .granipaSecondaryControl()
                            Button("Open") { NSWorkspace.shared.open(OpenLogiModule.appURL) }
                                .granipaSecondaryControl()
                        } else {
                            Button("Install") { Task { await module.install() } }
                                .granipaSecondaryControl()
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                }

                if let error = module.errorMessage {
                    SettingsNotice(text: error)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
                if logiOptionsRunning {
                    SettingsNotice(
                        text: "Logi Options+ is running. Uninstall or quit it before opening OpenLogi: only one of them can control the mouse."
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }

                SettingsDivider()

                SettingsRow(
                    title: "Source code",
                    subtitle: "Grañipa installs version \(OpenLogiModule.version) only after checking its fingerprint and signature."
                ) {
                    Link("View on GitHub", destination: OpenLogiModule.sourceURL)
                        .font(.system(size: 12, weight: .medium))
                }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in refresh() }
        .alert("Remove OpenLogi?", isPresented: $confirmRemove) {
            Button("Move to Trash", role: .destructive) { module.remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your mouse goes back to its standard behavior. OpenLogi's settings stay in ~/.config/openlogi.")
        }
    }

    private func refresh() {
        module.refresh()
        logiOptionsRunning = OpenLogiModule.isLogiOptionsRunning
    }
}
