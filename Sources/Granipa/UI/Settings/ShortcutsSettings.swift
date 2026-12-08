import Carbon.HIToolbox
import SwiftUI

private enum ShortcutRecordTarget: Equatable {
    case extra(ExtraShortcut)
    case window(WindowAction)
}

struct ShortcutsSettings: View {
    @State private var hyperRaw = WindowHyperKey.current.rawValue
    @AppStorage("windowSnappingEnabled") private var snapping = true
    @State private var recording: ShortcutRecordTarget?
    @State private var captureMonitor: Any?
    @State private var stamp = 0

    private var hyper: WindowHyperKey {
        WindowHyperKey(rawValue: hyperRaw) ?? .off
    }

    var body: some View {
        SettingsScrollBody {
            SettingsGroup(
                "Macro key",
                footer: "Click any binding and press the new shortcut. Esc cancels. Hold-to-dictate stays in Settings → Dictation."
            ) {
                SettingsRow(title: "Global macro key", subtitle: hyperHelp) {
                    Menu {
                        ForEach(WindowHyperKey.allCases) { key in
                            Button(key.title) { hyperRaw = key.rawValue }
                        }
                    } label: {
                        SettingsMenuLabel(title: hyper.title)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(Theme.textPrimary)
                    .onChange(of: hyperRaw) {
                        WindowHyperKey.setCurrent(hyper)
                        ShortcutHub.shared.rebind()
                    }
                }
            }

            SettingsGroup("Productivity") {
                shortcutList(
                    items: [ExtraShortcut.clipboard, .ocr, .emoji, .history].map {
                        (
                            $0.title,
                            WindowShortcuts.chordLabel(for: $0, hyper: hyper),
                            ShortcutRecordTarget.extra($0)
                        )
                    })
            }

            if snapping {
                SettingsGroup("Windows") {
                    shortcutList(
                        items: [
                            WindowAction.leftHalf, .rightHalf, .topHalf, .bottomHalf,
                            .maximize, .center, .restore,
                        ].map {
                            (
                                $0.title,
                                WindowShortcuts.chordLabel(for: $0, hyper: hyper),
                                ShortcutRecordTarget.window($0)
                            )
                        })
                }

                SettingsGroup("Quarters") {
                    shortcutList(
                        items: [
                            WindowAction.topLeft, .topRight, .bottomLeft, .bottomRight,
                        ].map {
                            (
                                $0.title,
                                WindowShortcuts.chordLabel(for: $0, hyper: hyper),
                                ShortcutRecordTarget.window($0)
                            )
                        })
                }

                SettingsGroup("Thirds") {
                    shortcutList(
                        items: [
                            WindowAction.firstThird, .centerThird, .lastThird,
                        ].map {
                            (
                                $0.title,
                                WindowShortcuts.chordLabel(for: $0, hyper: hyper),
                                ShortcutRecordTarget.window($0)
                            )
                        })
                }
            }

            HStack {
                Button("Reset shortcuts") {
                    let wasOff = hyperRaw == WindowHyperKey.off.rawValue
                    WindowShortcuts.reset()
                    hyperRaw = WindowHyperKey.off.rawValue
                    stamp += 1
                    if wasOff {
                        ShortcutHub.shared.rebind()
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .granipaSecondaryControl()
                Spacer()
            }
        }
        .onDisappear { stopCapture() }
    }

    private func shortcutList(
        items: [(title: String, label: String, target: ShortcutRecordTarget)]
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                recorderRow(title: item.title, label: item.label, target: item.target)
                if index < items.count - 1 {
                    SettingsDivider()
                }
            }
        }
    }

    private var hyperHelp: String {
        switch hyper {
        case .off:
            "Shortcuts keep their built-in modifiers (⌥⇧ for tools, ⌃⌥ for windows)."
        case .capsLock:
            "Press Caps Lock to arm, then a key (⇪V clipboard, ⇪← left half). Press again to exit."
        case .rightShift, .rightCommand, .rightOption:
            "Hold the macro key, then press a shortcut. Requires Accessibility."
        }
    }

    private func recorderRow(title: String, label: String, target: ShortcutRecordTarget) -> some View {
        let isRecording = recording == target
        return HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Button {
                if isRecording {
                    stopCapture()
                } else {
                    beginCapture(target)
                }
            } label: {
                Text(isRecording ? "Press keys…" : label)
                    .font(.system(size: 11.5, weight: .medium).monospaced())
                    .foregroundStyle(isRecording ? Theme.accent : Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        isRecording ? Theme.accentSoft : Theme.surfaceInput,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isRecording ? Theme.accentBorder : Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .id("\(title)-\(stamp)-\(hyperRaw)")
    }

    private func beginCapture(_ target: ShortcutRecordTarget) {
        stopCapture()
        recording = target
        captureMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = UInt32(event.keyCode)
            if Int(event.keyCode) == kVK_Escape {
                stopCapture()
                return nil
            }
            if let hyperCode = hyper.keyCode, code == hyperCode {
                return nil
            }
            if HotkeyBinding.modifierFlag(forKeyCode: code) != nil {
                return nil
            }
            let mods = HotkeyBinding.carbonModifiers(from: event.modifierFlags)
            if hyper == .off, mods == 0 {
                return nil
            }
            switch target {
            case .extra(let item):
                ExtraShortcut.setChord(
                    keyCode: code,
                    modifiers: hyper == .off ? mods : item.fallbackModifiers,
                    for: item)
            case .window(let action):
                WindowShortcuts.setChord(
                    keyCode: code,
                    modifiers: hyper == .off ? mods : WindowShortcuts.defaultModifiers(for: action),
                    for: action)
            }
            stamp += 1
            ShortcutHub.shared.rebind()
            stopCapture()
            return nil
        }
    }

    private func stopCapture() {
        if let captureMonitor {
            NSEvent.removeMonitor(captureMonitor)
        }
        captureMonitor = nil
        recording = nil
    }
}
