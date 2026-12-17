import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @AppStorage("omemoByDefault") private var omemoByDefault = true

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        AvatarView(name: model.account.displayName ?? model.myJid, seed: model.myJid, size: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: model.account.displayName ?? model.myJid).font(.headline)
                            Text(verbatim: model.myJid).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                } footer: {
                    if model.isDemo {
                        Text("You are viewing sample data. Connecting to an XMPP server arrives in the next milestone.")
                    }
                }

                Section {
                    Toggle("Use OMEMO by default", isOn: $omemoByDefault)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("New chats are end-to-end encrypted with OMEMO when your contact supports it.")
                }

                Section {
                    Text("Notifications appear while Mintza is open. Push notifications in the background need a paid Apple developer account and will be added later.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Notifications")
                }

                Section {
                    LabeledContent("Version", value: appVersion)
                    NavigationLink("Diagnostics") { DiagnosticsView() }
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("Settings")
        }
    }
}
