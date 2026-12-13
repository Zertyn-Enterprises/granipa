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
                    subtitle: "Listens on localhost only with bearer token authentication.",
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
                        Text(token.prefix(12) + "…")
                            .font(.system(size: 12).monospaced())
                            .foregroundStyle(Theme.textSecondary)
                        Button("Copy") {
                            copyBearer(token)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .granipaSecondaryControl()
                        Button("Regenerate") {
                            UserDefaults.standard.removeObject(forKey: "apiToken")
                            token = AppState.apiToken()
                            app.restartAPIServer()
                        }
                        .font(.system(size: 12, weight: .medium))
                        .granipaSecondaryControl()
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

@MainActor
private func copyBearer(_ value: String) {
    let board = NSPasteboard.general
    board.clearContents()
    let item = NSPasteboardItem()
    item.setString(value, forType: .string)
    item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    if board.writeObjects([item]) { ToastController.shared.show("Token copied") }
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
                      footer: "Only share the agent token with trusted local clients. Access covers all projects, including archived notes and transcripts. Write access also allows AI enhancement with your configured provider.") {
            SettingsRow(title: "Workspace access", subtitle: enabled ? "Applies to the separate agent token." : "Enable the local server above to connect.") {
                Picker("Workspace access", selection: $access) {
                    ForEach(WorkspaceAccess.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(width: 149)
                .disabled(!hasToken && access == .off)
                .onChange(of: access) { app.restartAPIServer() }
            }
            SettingsDivider()
            SettingsRow(title: "Agent token", subtitle: "Stored in this Mac’s Keychain.") {
                HStack(spacing: 8) {
                    if hasToken {
                        Button("Copy") {
                            if let value = KeychainStore.get(account: KeychainStore.workspaceTokenAccount) {
                                copyBearer(value)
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
                Text("Payloads are signed with X-Granipa-Signature (HMAC-SHA256).")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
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
                    title: "No webhooks",
                    message: "Push transcripts and notes to your own endpoints when meetings finish.")
                .padding(.top, 36)
            } else {
                VStack(spacing: 12) {
                    ForEach(app.webhooks) { webhook in
                        WebhookEditor(
                            webhook: draftBinding(webhook),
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
                Text(webhook.secret)
                    .font(.system(size: 11).monospaced())
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(webhook.secret, forType: .string)
                    ToastController.shared.show("Secret copied")
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Copy signing secret")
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
                .accessibilityLabel("Enable webhook")
            Button("Save") { onSave(webhook) }
                .font(.system(size: 12, weight: .medium))
                .granipaSecondaryControl()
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
