import MintzoCore
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let launch: AppLaunch
    @AppStorage(Preferences.omemoByDefaultKey) private var omemoByDefault = true
    @AppStorage(Preferences.readMarkersKey) private var sendsReadMarkers = true
    @AppStorage(Preferences.typingStateKey) private var sendsTypingState = true
    @AppStorage(Preferences.notificationPreviewsKey) private var showsPreviews = true
    @AppStorage(Preferences.sharesLocalTimeKey) private var sharesLocalTime = false
    @State private var confirmsSignOut = false

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private var profileHeader: some View {
        HStack(spacing: 14) {
            AvatarView(name: model.account.displayName ?? model.myJid, seed: model.myJid, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.account.displayName ?? model.myJid).font(.headline)
                Text(verbatim: model.myJid).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var profileRow: some View {
        if model.isDemo {
            profileHeader
        } else {
            NavigationLink { ProfileView(model: model) } label: { profileHeader }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    profileRow

                    if model.isDemo {
                        Button("Sign in with your account") { launch.leaveDemo() }
                    } else {
                        HStack(spacing: 8) {
                            Circle().fill(model.connectionStatus.indicatorColor).frame(width: 9, height: 9)
                            Text(verbatim: model.connectionStatus.label).font(.subheadline)
                        }
                        .accessibilityElement(children: .combine)
                        if model.canSetStatus {
                            NavigationLink { StatusView(model: model) } label: {
                                LabeledContent("Status") {
                                    HStack(spacing: 6) {
                                        Circle().fill(model.ownStatus.availability.color).frame(width: 9, height: 9)
                                        Text(verbatim: model.ownStatus.statusText ?? model.ownStatus.availability.localizedText)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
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
                    Toggle("Send read receipts", isOn: $sendsReadMarkers)
                    Toggle("Send typing notifications", isOn: $sendsTypingState)
                    if !model.isDemo {
                        Toggle("Share my local time", isOn: $sharesLocalTime)
                    }
                    if model.canSetArchivePolicy {
                        NavigationLink("Message archive") { ArchiveSettingsView(model: model) }
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("New chats are end-to-end encrypted with OMEMO when your contact supports it.")
                        if !model.supportsEncryption {
                            Text("OMEMO couldn't be set up on this device, so messages are protected only by the connection to your server.")
                        }
                        Text("Read receipts and typing notifications are only sent to contacts you share presence with.")
                        if !model.isDemo {
                            Text("Sharing your local time lets contacts see what time it is for you.")
                        }
                    }
                }

                Section {
                    NavigationLink("Reaction emojis") { ReactionEmojisView() }
                } header: {
                    Text("Chats")
                }

                Section {
                    Toggle("Show message previews", isOn: $showsPreviews)
                    Text("Notifications appear while Mintzo is open. Push notifications in the background need a paid Apple developer account and will be added later.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Notifications")
                }

                Section {
                    LabeledContent("Version", value: appVersion)
                    NavigationLink("Diagnostics") { DiagnosticsView(session: model.session) }
                    NavigationLink("Open-source licenses") { LicensesView() }
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("Settings")
            .onChange(of: sendsReadMarkers) { model.applyPrivacy() }
            .onChange(of: sendsTypingState) { model.applyPrivacy() }
            .onChange(of: sharesLocalTime) { model.applyTimeSharing() }
            .confirmationDialog("Sign out of \(model.myJid)?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await launch.signOut() } }
            } message: {
                Text("Chats and contacts stored on this device will be removed. Your server keeps your account.")
            }
        }
    }
}
