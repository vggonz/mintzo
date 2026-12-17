import MintzaCalls
import MintzaCore
import MintzaXMPP
import SwiftUI

/// Temporary screen that verifies every dependency links and runs on the device.
/// It is replaced by the real tab shell in the design-system phase.
struct BootstrapView: View {
    @State private var checks: [Check] = []

    struct Check: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let passed: Bool
    }

    var body: some View {
        NavigationStack {
            List(checks) { check in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: check.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(check.passed ? .green : .red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(check.title).font(.headline)
                        Text(check.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Mintza")
            .overlay {
                if checks.isEmpty { ProgressView() }
            }
        }
        .task { await runChecks() }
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
