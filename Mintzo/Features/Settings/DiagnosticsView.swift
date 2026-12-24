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
    @State private var connectionLogFile: URL?
    @State private var notificationLogFile: URL?
    @AppStorage(ExtensionLog.detailedLoggingKey) private var detailedLogging = false
    @AppStorage(Preferences.chatListModeKey) private var chatListMode = ChatListMode.full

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

            Section {
                Toggle("Detailed logging", isOn: $detailedLogging)
            } footer: {
                Text("Records extra technical detail, such as how messages are laid out and how links are handled, to help find a problem. It is off by default. Shared logs have addresses and server names replaced.")
            }

            if detailedLogging {
                Section {
                    Picker(selection: $chatListMode) {
                        Text(verbatim: "Lazy (previous)").tag(ChatListMode.lazy)
                        Text(verbatim: "Full").tag(ChatListMode.full)
                        Text(verbatim: "UIKit list").tag(ChatListMode.uikit)
                    } label: {
                        Text(verbatim: "Chat list")
                    }
                } footer: {
                    Text(verbatim: "Temporary, to compare how long messages and layout changes behave. Reopen the chat after changing it.")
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
                        Text("Connection events, which include contact addresses and server names, but never messages or passwords. The log is kept in memory and starts empty each time the app is opened. Shared files have those addresses and names replaced.")
                    }
                }

                Section {
                    if let connectionLogFile {
                        ShareLink(item: connectionLogFile) {
                            Label("Share connection log", systemImage: "square.and.arrow.up")
                        }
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
                    if let notificationLogFile {
                        ShareLink(item: notificationLogFile) {
                            Label("Share notification log", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button(role: .destructive) {
                        ExtensionLog.clear()
                        extensionLog = []
                        refreshExports()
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
            refreshExports()
        }
        .onChange(of: session?.log.count) { refreshExports() }
        .onDisappear { LogExport.removeAll() }
    }

    /// The logs are shared as text files, which every app accepts, rather than as plain text: Mintzo's own share
    /// extension, for one, found nothing to send in a very long text.
    private func refreshExports() {
        connectionLogFile = session.flatMap { LogExport.write($0.logText, name: "mintzo-connection-log") }
        notificationLogFile = extensionLog.isEmpty
            ? nil : LogExport.write(extensionLog.joined(separator: "\n"), name: "mintzo-notification-log")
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

/// The log files offered for sharing, in a folder of their own in the temporary directory. A file keeps its name for as
/// long as the screen is open, so a log that grows under an open share sheet is rewritten in place.
@MainActor
private enum LogExport {
    private static var stamp: String?

    private static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LogExports", isDirectory: true)
    }

    /// Everything written is passed through `LogRedactor` first: the logs name contacts, rooms and servers, and what
    /// leaves the device should not.
    static func write(_ text: String, name: String) -> URL? {
        let stamp = stamp ?? makeStamp()
        self.stamp = stamp
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("\(name)-\(stamp).txt")
            try Data(LogRedactor.redact(text).utf8).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    static func removeAll() {
        stamp = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private static func makeStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
