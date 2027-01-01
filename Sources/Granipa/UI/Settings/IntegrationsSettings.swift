import SwiftUI

struct APISettings: View {
    @Environment(AppState.self) private var app
    @AppStorage("apiEnabled") private var apiEnabled = false
    @AppStorage("apiPort") private var apiPort = 7799
    @State private var token = AppState.apiToken()
    @FocusState private var portFocused: Bool

    var body: some View {
        SettingsScrollBody {
            SettingsGroup("Local REST API") {
                SettingsToggleRow(
                    title: "Enable server",
                    subtitle: "Lets other programs on this Mac read your meetings, with the token below.",
                    isOn: $apiEnabled)
                .onChange(of: apiEnabled) { app.restartAPIServer() }

                if let error = app.apiServerError {
                    SettingsNotice(text: error)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }

                SettingsDivider()

                SettingsRow(title: "Port") {
                    SettingsInputContainer(focused: portFocused) {
                        TextField(
                            "7799",
                            value: Binding(
                                get: { apiPort },
                                set: { apiPort = Int(APIServer.port(stored: $0)) }),
                            format: .number.grouping(.never))
                        .monospacedDigit()
                        .focused($portFocused)
                        .onSubmit { app.restartAPIServer() }
                        .onChange(of: portFocused) { _, focused in
                            if !focused, apiEnabled {
                                app.restartAPIServer()
                            }
                        }
                    }
                    .frame(width: 96)
                }

                SettingsDivider()

                SettingsRow(title: "Bearer token") {
                    HStack(spacing: 8) {
                        Text(hiddenSecret)
                            .font(.system(size: 12).monospaced())
                            .foregroundStyle(Theme.textSecondary)
                        Button("Copy") {
                            copySecret(token)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .granipaSecondaryControl()
                        .help("Copy the token")
                        Button("Regenerate") {
                            UserDefaults.standard.removeObject(forKey: "apiToken")
                            token = AppState.apiToken()
                            app.restartAPIServer()
                        }
                        .font(.system(size: 12, weight: .medium))
                        .granipaSecondaryControl()
                        .help("Make a new token. Programs using the old one stop working.")
                    }
                }
            }

            AgentSettings(port: APIServer.port(stored: apiPort), enabled: apiEnabled)
            SettingsGroup(
                "Meeting API endpoints",
                footer: "Include header: Authorization: Bearer <token>"
            ) {
                Text(
                    """
                    GET  /v1/folders
                    GET  /v1/meetings
                    GET  /v1/meetings/{id}
                    GET  /v1/meetings/{id}/transcript
                    GET  /v1/meetings/{id}/notes
                    POST /v1/meetings/{id}/enhance
                    """
                )
                .font(.system(size: 12).monospaced())
                .lineSpacing(4)
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// What a secret looks like on screen: it is there, and it can only be copied.
private let hiddenSecret = String(repeating: "•", count: 12)

/// Marked as concealed, so clipboard histories leave it out.
@MainActor
private func copySecret(_ value: String, toast: String = "Token copied") {
    let board = NSPasteboard.general
    board.clearContents()
    let item = NSPasteboardItem()
    item.setString(value, forType: .string)
    item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    if board.writeObjects([item]) { ToastController.shared.show(toast) }
}

private struct AgentSettings: View {
    @Environment(AppState.self) private var app
    @AppStorage("workspaceAccess") private var access = WorkspaceAccess.off
    @State private var hasToken = false
    @State private var keyError: String?
    @State private var rotate = false
    let port: UInt16
    let enabled: Bool

    var body: some View {
        SettingsGroup("Agents · MCP & REST",
                      footer: "Give the agent token only to programs you trust. It opens all projects, with archived notes and transcripts. Write access can also have your AI write notes.") {
            SettingsRow(title: "Workspace access", subtitle: accessHelp) {
                Menu {
                    Picker("Workspace access", selection: $access) {
                        ForEach(WorkspaceAccess.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    SettingsMenuLabel(title: access.rawValue)
                }
                .neutralBorderlessMenu()
                .disabled(!hasToken && access == .off)
                .help(accessHelp)
                .accessibilityLabel("Workspace access")
                .onChange(of: access) { app.restartAPIServer() }
            }
            SettingsDivider()
            SettingsRow(title: "Agent token", subtitle: "Stored in this Mac’s Keychain.") {
                HStack(spacing: 8) {
                    if hasToken {
                        Button("Copy") {
                            if let value = KeychainStore.get(account: KeychainStore.workspaceTokenAccount) {
                                copySecret(value)
                            } else { keyError = "Unable to read the agent token from Keychain." }
                        }.granipaSecondaryControl()
                        Button("Regenerate") { rotate = true }.granipaSecondaryControl()
                    } else {
                        Button("Create token") { createToken() }.granipaSecondaryControl()
                    }
                }
                .font(.system(size: 12, weight: .medium))
            }
            if let keyError { SettingsNotice(text: keyError).padding(.horizontal, 16) }
            endpoint("MCP · Streamable HTTP", "/mcp")
            endpoint("REST · Tool catalog", "/v1/workspace")
        }
        .onAppear { hasToken = KeychainStore.get(account: KeychainStore.workspaceTokenAccount) != nil }
        .confirmationDialog("Replace the agent token?", isPresented: $rotate) {
            Button("Regenerate", role: .destructive) { createToken() }
        } message: { Text("Existing clients will need the new token.") }
    }

    private var accessHelp: String {
        if !hasToken && access == .off { return "Create an agent token below first." }
        return enabled ? "What a program with the agent token can do." : "Turn on the server above to connect."
    }

    @ViewBuilder private func endpoint(_ title: String, _ path: String) -> some View {
        let url = "http://127.0.0.1:\(port)" + path
        SettingsDivider()
        SettingsRow(title: title, subtitle: url) {
            Button("Copy URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
                ToastController.shared.show("URL copied")
            }
            .font(.system(size: 12, weight: .medium))
            .granipaSecondaryControl()
        }
    }

    private func createToken() {
        guard KeychainStore.set(AppState.newAPIToken(), account: KeychainStore.workspaceTokenAccount) else {
            keyError = "Keychain could not save the token."
            return
        }
        keyError = nil
        hasToken = true
        app.restartAPIServer()
    }
}

struct WebhookSettings: View {
    @Environment(AppState.self) private var app
    @Binding var drafts: EditorDrafts<Webhook>

    var body: some View {
        SettingsScrollBody {
            HStack {
                Text("Each message is signed in X-Granipa-Signature (HMAC-SHA256).")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button {
                    app.saveWebhook(Webhook.new())
                } label: {
                    Label("Add webhook", systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                }
                .granipaSecondaryControl()
            }

            if app.webhooks.isEmpty {
                EmptyStateView(
                    icon: "arrow.up.right.square",
                    title: "No webhooks yet",
                    message: "Add one to send the transcript and the notes to your own service when a meeting ends.")
                .padding(.top, 36)
            } else {
                VStack(spacing: 12) {
                    ForEach(app.webhooks) { webhook in
                        WebhookEditor(
                            webhook: draftBinding(webhook), changed: drafts[webhook] != webhook,
                            onSave: { updated in
                                app.saveWebhook(updated)
                                drafts.remove(id: updated.id)
                                ToastController.shared.show("Webhook saved")
                            },
                            onDelete: {
                                app.deleteWebhook(id: webhook.id)
                                drafts.remove(id: webhook.id)
                            })
                    }
                }
            }
        }
    }

    private func draftBinding(_ webhook: Webhook) -> Binding<Webhook> {
        Binding(
            get: { drafts[webhook] },
            set: { drafts[webhook] = $0 })
    }
}

private struct WebhookEditor: View {
    @Binding var webhook: Webhook
    let changed: Bool
    let onSave: (Webhook) -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    urlField
                    controls
                }
                VStack(alignment: .leading, spacing: 8) {
                    urlField
                    controls
                }
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 155), spacing: 6)],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(WebhookEvent.allCases, id: \.self) { event in
                    let active = webhook.subscribes(to: event)
                    Button {
                        var list = Set(webhook.eventList)
                        if active { list.remove(event) } else { list.insert(event) }
                        webhook.events = list.map(\.rawValue).sorted().joined(separator: ",")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: active ? "checkmark.square.fill" : "square")
                                .font(.system(size: 11))
                                .foregroundStyle(active ? Theme.accent : Theme.textTertiary)
                            Text(event.rawValue)
                                .font(.system(size: 11.5).monospaced())
                                .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            active ? Color.white.opacity(0.06) : Theme.surfaceInput,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Theme.borderSubtle, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Text("Secret")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
                Text(hiddenSecret)
                    .font(.system(size: 11).monospaced())
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel("Hidden")
                Spacer()
                Button {
                    copySecret(webhook.secret, toast: "Secret copied")
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Copy signing secret")
                .accessibilityLabel("Copy signing secret")
            }
        }
        .padding(16)
        .card(cornerRadius: Theme.radiusM)
    }

    private var urlField: some View {
        SettingsInputContainer {
            TextField("https://your-service.example/hook", text: $webhook.url)
                .monospaced()
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Toggle("Enabled", isOn: $webhook.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(webhook.enabled ? "Stop sending to this address" : "Send to this address")
                .accessibilityLabel("Enable webhook")
            Button("Save") { onSave(webhook) }
                .font(.system(size: 12, weight: .medium))
                .granipaSecondaryControl()
                .disabled(!changed)
                .help(changed ? "Save this webhook" : "Nothing to save yet")
            IconActionButton(
                systemImage: "trash",
                help: "Delete webhook",
                size: 26,
                iconSize: 11.5,
                destructive: true,
                action: onDelete)
        }
    }
}
