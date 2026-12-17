import MintzaCore
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let launch: AppLaunch
    @AppStorage("omemoByDefault") private var omemoByDefault = true
    @State private var confirmsSignOut = false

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

                    if model.isDemo {
                        Button("Sign in with your account") { launch.leaveDemo() }
                    } else {
                        HStack(spacing: 8) {
                            Circle().fill(model.connectionStatus.indicatorColor).frame(width: 9, height: 9)
                            Text(verbatim: model.connectionStatus.label).font(.subheadline)
                        }
                        .accessibilityElement(children: .combine)
                        NavigationLink("Server features") { ServerFeaturesView(model: model) }
                        Button("Sign out", role: .destructive) { confirmsSignOut = true }
                            .disabled(launch.isSigningOut)
                    }
                } header: {
                    Text("Account")
                } footer: {
                    if model.isDemo {
                        Text("You are viewing sample data. Sign in to use your own XMPP account.")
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
                    NavigationLink("Diagnostics") { DiagnosticsView(session: model.session) }
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Sign out of \(model.myJid)?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await launch.signOut() } }
            } message: {
                Text("Chats and contacts stored on this device will be removed. Your server keeps your account.")
            }
        }
    }
}
