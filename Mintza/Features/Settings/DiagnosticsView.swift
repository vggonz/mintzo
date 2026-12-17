import MintzaCalls
import MintzaCore
import MintzaXMPP
import SwiftUI

/// Verifies that every native dependency links and runs on the device, and shows the connection log.
/// Reachable from Settings → About.
struct DiagnosticsView: View {
    let session: XMPPAccountSession?
    @State private var checks: [Check] = []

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
                    ForEach(session.log.reversed()) { entry in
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
                    Text("Only connection events are recorded, never messages or passwords.")
                }

                Section {
                    ShareLink(item: Self.exportText(for: session)) {
                        Label("Share connection log", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if checks.isEmpty { ProgressView() }
        }
        .task { await runChecks() }
    }

    private static func exportText(for session: XMPPAccountSession) -> String {
        let lines = session.log.map { "\($0.date.formatted(.iso8601)) \($0.text)" }
        return (["Mintza connection log for \(session.jid)"] + lines).joined(separator: "\n")
    }

    private func runChecks() async {
        var results: [Check] = []

        do {
            let store = ChatStore(database: try MintzaDatabase.inMemory())
            let account = try await store.upsertAccount(jid: "me@example.org")
            results.append(Check(title: "MintzaCore + SQLite", detail: "Account row id \(account.id ?? -1)", passed: account.id != nil))
        } catch {
            results.append(Check(title: "MintzaCore + SQLite", detail: "\(error)", passed: false))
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
