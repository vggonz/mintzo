import MintzoCalls
import MintzoCore
import MintzoXMPP
import SwiftUI

/// Verifies that every native dependency links and runs on the device, and shows the connection log.
/// Reachable from Settings → About.
struct DiagnosticsView: View {
    let session: XMPPAccountSession?
    var previews: LinkPreviews?
    @State private var checks: [Check] = []
    @State private var extensionLog: [String] = []
    @State private var previewLog: [LinkPreviews.Entry] = []

    /// How many of the newest log entries the list shows; sharing includes the whole log.
    private static let shownEntries = 40

    struct Check: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let passed: Bool
    }

    var body: some View {
        List {
            Section {
                ForEach(checks) { check in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: check.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(check.passed ? .green : .red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: check.title).font(.headline)
                            Text(verbatim: check.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if let session {
                Section {
                    if session.log.isEmpty {
                        Text("Nothing logged yet.").foregroundStyle(.secondary)
                    }
                    ForEach(session.log.suffix(Self.shownEntries).reversed()) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: entry.text).font(.footnote)
                            Text(verbatim: entry.date.formatted(date: .abbreviated, time: .standard))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text("Connection log")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if session.log.count > Self.shownEntries {
                            Text("Showing the latest \(Self.shownEntries) of \(session.log.count) events. Sharing includes all of them.")
                        }
                        Text("Only connection events are recorded, never messages or passwords. The log is kept in memory and starts empty each time the app is opened.")
                    }
                }

                Section {
                    ShareLink(item: session.logText) {
                        Label("Share connection log", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        session.clearLog()
                    } label: {
                        Label("Clear connection log", systemImage: "trash")
                    }
                    .disabled(session.log.isEmpty)
                }
            }

            if previews != nil {
                Section {
                    if Preferences.showsLinkPreviews {
                        Text("Switched on")
                    } else {
                        Text("Switched off in Settings, Chats")
                    }
                    if previewLog.isEmpty {
                        Text("Nothing logged yet.").foregroundStyle(.secondary)
                    }
                    ForEach(previewLog.suffix(Self.shownEntries).reversed()) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: entry.text).font(.footnote)
                            Text(verbatim: entry.date.formatted(date: .abbreviated, time: .standard))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text("Link previews")
                } footer: {
                    Text("The site each link preview request went to and how it ended, never the full address or the message. The list is kept in memory and starts empty each time the app is opened.")
                }
            }

            if SharedContainer.isShared || !extensionLog.isEmpty {
                Section {
                    if extensionLog.isEmpty {
                        Text("Nothing logged yet.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(extensionLog.suffix(Self.shownEntries).reversed().enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line).font(.caption.monospaced())
                    }
                } header: {
                    Text("Extensions")
                } footer: {
                    Text("What the extensions did when a push arrived or something was shared, and what each background refresh found. They never record messages or passwords, and the log is trimmed when it grows.")
                }

                Section {
                    ShareLink(item: extensionLog.joined(separator: "\n")) {
                        Label("Share notification log", systemImage: "square.and.arrow.up")
                    }
                    .disabled(extensionLog.isEmpty)
                    Button(role: .destructive) {
                        ExtensionLog.clear()
                        extensionLog = []
                    } label: {
                        Label("Clear notification log", systemImage: "trash")
                    }
                    .disabled(extensionLog.isEmpty)
                }
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if checks.isEmpty { ProgressView() }
        }
        .task { await runChecks() }
        .onAppear {
            extensionLog = ExtensionLog.read().split(separator: "\n").map(String.init)
            previewLog = previews?.history ?? []
        }
    }

    private func runChecks() async {
        var results: [Check] = []

        do {
            let store = ChatStore(database: try MintzoDatabase.inMemory())
            let account = try await store.upsertAccount(jid: "me@example.org")
            results.append(Check(title: "MintzoCore + SQLite", detail: "Account row id \(account.id ?? -1)", passed: account.id != nil))
        } catch {
            results.append(Check(title: "MintzoCore + SQLite", detail: "\(error)", passed: false))
        }

        results.append(Check(
            title: "Martin (XMPP)", detail: "Client created",
            passed: XMPPDiagnostics.canCreateClient()))
        results.append(Check(
            title: "MartinOMEMO", detail: XMPPDiagnostics.omemoNamespace,
            passed: !XMPPDiagnostics.omemoNamespace.isEmpty))
        results.append(Check(
            title: "WebRTC", detail: "Peer connection factory created",
            passed: CallsDiagnostics.canCreatePeerConnectionFactory()))

        checks = results
    }
}
