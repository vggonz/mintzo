import MintzoCore
import SwiftUI

/// Settings that concern the account: what the server offers, who is blocked, the encryption keys and signing out.
struct SettingsAccountView: View {
    let model: AppModel
    let launch: AppLaunch
    @State private var confirmsSignOut = false

    var body: some View {
        Form {
            Section {
                NavigationLink("Server features") { ServerFeaturesView(model: model) }
                if model.supportsBlocking {
                    NavigationLink("Blocked contacts") { BlockedContactsView(model: model) }
                }
                if model.supportsEncryption {
                    NavigationLink("Encryption keys") { EncryptionDetailsView(model: model, jid: model.myJid) }
                }
                if model.supportsAccountManagement {
                    NavigationLink("Manage account") { ManageAccountView(model: model, launch: launch) }
                }
            }
            Section {
                Button("Sign out", role: .destructive) { confirmsSignOut = true }
                    .disabled(launch.isSigningOut)
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Sign out of \(model.myJid)?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await launch.signOut() } }
        } message: {
            Text("Chats and contacts stored on this device will be removed. Your server keeps your account.")
        }
    }
}
